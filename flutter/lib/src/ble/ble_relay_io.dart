import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileMode, Platform;

import 'package:flutter/foundation.dart'
    show ValueNotifier, debugPrint, kDebugMode;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api.dart' as api;
import '../auth.dart' as auth;
import '../platform/call_alerts.dart';
import '../platform/kv_store.dart' as kv;
import '../watch_map_install.dart' as watch_map_install;

/// Runs a BLE relay session when the debug trigger file exists.
///
/// The trigger (`ble_auto.json` in the app documents dir) is created via
/// `adb shell run-as`, so this can only happen on debug builds and is the
/// entry point for unattended, hardware-in-the-loop debugging. The file is
/// consumed on launch; the app then continues to start normally.
/// Fired when a background sync session completes (app-open sync) so
/// listeners such as the Morning tab can reload.
final ValueNotifier<DateTime> lastSyncCompleted = ValueNotifier(
  DateTime.fromMillisecondsSinceEpoch(0),
);

/// Current watch-sync phase, shown by the global sync banner in every tab.
/// Null when idle; otherwise a short text like "fetching Hrv (round 2)" —
/// transport phases come from the relay session, fetch detail from the
/// server's progress events.
final ValueNotifier<String?> syncPhase = ValueNotifier(null);

/// Where the address of the last synced watch is remembered.
const String kWatchMacKey = 'ble_watch_mac';

Future<void> autoSyncIfTriggered() async {
  if (!kDebugMode) return;
  try {
    final dir = await getApplicationDocumentsDirectory();
    final trigger = File('${dir.path}/ble_auto.json');
    if (!await trigger.exists()) return;

    Map<String, dynamic> cfg = {};
    try {
      cfg = jsonDecode(await trigger.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      // malformed trigger: run with defaults
    }
    await trigger.delete();

    // Map install: build tiles on the backend from a GPX stored in the app
    // documents dir, then auto-transfer them over the watch hotspot + FTP.
    final mapInstall = cfg['map_install'] as Map<String, dynamic>?;
    if (mapInstall != null) {
      _mapInstallRunning = true;
      unawaited(_triggeredMapInstall(mapInstall, dir.path));
      return;
    }

    final timeoutSecs = (cfg['timeout_s'] as num?)?.toInt() ?? 240;
    final controls = (cfg['controls'] as List?)
        ?.whereType<Map<String, dynamic>>()
        .toList();
    Map<String, dynamic> outcome;
    if (controls != null && controls.isNotEmpty) {
      // Watch-control session (Wi-Fi hotspot / FTP) instead of a sync.
      // Block app-open syncs for the whole session: the GATT link serves
      // one session at a time, and a held session outlives its actions
      // (the flag clears in the relay session's _finish).
      _watchBusy = true;
      if (cfg['hold'] == true) {
        outcome = await startHeldWatchTransfer(
          actions: controls,
          timeout: Duration(seconds: timeoutSecs),
        );
      } else {
        _watchBusy = false;
        outcome = await runTransferSession(
          actions: controls,
          timeout: Duration(seconds: timeoutSecs),
        );
      }
    } else {
      outcome = await runRelaySession(
        timeout: Duration(seconds: timeoutSecs),
        source: 'adb',
      );
    }

    await File(
      '${dir.path}/ble_last_result.json',
    ).writeAsString(jsonEncode(outcome));
    // Grep targets for the adb debug loop.
    // ignore: avoid_print
    print('BLE_SYNC_RESULT: ${outcome['status']} reason=${outcome['reason']}');
    if (outcome['controls_results'] != null) {
      // ignore: avoid_print
      print('BLE_CONTROLS_RESULT: ${jsonEncode(outcome['controls_results'])}');
    }
  } catch (e) {
    // ignore: avoid_print
    print('BLE_SYNC_RESULT: fail reason=exception error=$e');
  }
}

/// Set while a sync relay session is in flight — the watch serves one GATT
/// conversation, so a second concurrent session breaks both (also enforced
/// server-side; this guard just avoids the pointless attempt).
bool _syncInFlight = false;

/// Set while [runTransferSession] uses the watch.
bool _transferInFlight = false;

/// Manual sync for the debug tab: connects to the watch through the backend
/// and returns a one-line outcome.
Future<String> startManualSync() async {
  if (_syncInFlight) {
    return 'busy (a sync is already running — wait for it to finish)';
  }
  _syncInFlight = true;
  try {
    final outcome = await runRelaySession(
      timeout: const Duration(minutes: 20),
      source: 'manual',
    );
    await _writeLastResult(outcome);
    lastSyncCompleted.value = DateTime.now();
    final errors = (outcome['fetch_errors'] as num?)?.toInt() ?? 0;
    final base =
        '${outcome['status']} (${outcome['reason']}, phase: ${outcome['phase']}, '
        'notify frames: ${outcome['notify_frames']})';
    if (errors > 0) {
      return '$base — $errors fetch(es) failed, watch did not answer';
    }
    return base;
  } finally {
    _syncInFlight = false;
  }
}

/// Automatically syncs the watch when the app is opened. Runs in the
/// background (the UI is already up); skipped when the last sync attempt was
/// less than 10 minutes ago, on non-BLE platforms, or when not logged in.
Future<void> autoSyncOnAppOpen() async {
  if (!kDebugMode && !Platform.isAndroid && !Platform.isIOS) return;
  if (_mapInstallRunning || _watchBusy || _syncInFlight) return; // watch busy
  if (_transferInFlight || (activeWatchTransfer?.isAlive ?? false)) return;
  if (auth.Auth.refreshToken == null || auth.Auth.refreshToken!.isEmpty) {
    return;
  }
  _syncInFlight = true;
  try {
    final dir = await getApplicationDocumentsDirectory();
    final resultFile = File('${dir.path}/ble_last_result.json');
    if (await resultFile.exists()) {
      final last =
          jsonDecode(await resultFile.readAsString()) as Map<String, dynamic>;
      final finished = DateTime.tryParse(last['finished_at'] as String? ?? '');
      if (finished != null &&
          DateTime.now().difference(finished) < const Duration(minutes: 10)) {
        return;
      }
    }
    final outcome = await runRelaySession(
      timeout: const Duration(minutes: 20),
      source: 'app_open',
    );
    await _writeLastResult(outcome);
    lastSyncCompleted.value = DateTime.now();
    // Grep target for the adb debug loop.
    // ignore: avoid_print
    print('BLE_SYNC_RESULT: ${outcome['status']} reason=${outcome['reason']}');
  } catch (e) {
    // ignore: avoid_print
    print('BLE_SYNC_RESULT: fail reason=exception error=$e');
  } finally {
    _syncInFlight = false;
  }
}

/// Debug trigger for the fully automated map install: builds tiles on the
/// backend from a GPX stored in the app documents dir, then transfers them
/// over the watch hotspot + FTP (held BLE session, Wi-Fi join, upload).
/// Trigger JSON: `{"map_install": {"gpx": "test.gpx",
/// "style": "cheetah-topo"}}`.
Future<void> _triggeredMapInstall(
  Map<String, dynamic> cfg,
  String docsPath,
) async {
  // Log to stdout (logcat) AND a file — the main logcat buffer rotates fast
  // under BLE debug spam, so the file is the reliable record.
  final logFile = File('$docsPath/map_install.log');
  void log(String msg) {
    // Grep target for the adb debug loop.
    // ignore: avoid_print
    print('MAP_INSTALL: $msg');
    try {
      logFile.writeAsStringSync(
        '${DateTime.now().toIso8601String()} $msg\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  }

  try {
    final gpxName = (cfg['gpx'] as String?) ?? 'test.gpx';
    final style = (cfg['style'] as String?) ?? 'cheetah-topo';

    final gpxBytes = await File('$docsPath/$gpxName').readAsBytes();
    log('GPX loaded (${gpxBytes.length} bytes), building tiles…');

    final jobId = await api.startMapJob(gpxBytes, gpxName, style: style);
    while (true) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final job = await api.getMapJob(jobId);
      if (job == null) throw Exception('Build job lost');
      for (final line in (job['logs'] as List? ?? const [])) {
        log('build | $line');
      }
      final status = (job['status'] ?? '') as String;
      if (status == 'done') {
        log('Build done');
        break;
      }
      if (status == 'error') {
        throw Exception('Build failed: ${job['error'] ?? 'unknown'}');
      }
    }

    final zipBytes = await api.downloadMapZip(jobId);
    log('ZIP downloaded (${zipBytes.length} bytes)');

    await watch_map_install.WatchMapInstaller.installFromZip(
      zipBytes: zipBytes,
      routeBytes: gpxBytes,
      routeName: gpxName.replaceFirst(
        RegExp(r'\.gpx$', caseSensitive: false),
        '',
      ),
      log: log,
    );
    // Grep target for the adb debug loop.
    // ignore: avoid_print
    print('MAP_RESULT: ok');
  } catch (e) {
    // Grep target for the adb debug loop.
    // ignore: avoid_print
    print('MAP_RESULT: fail error=$e');
  }
}

/// Null when the login is fresh, otherwise why the session can't start.
Future<String?> _renewLogin() async {
  try {
    await api.renewSession();
    return null;
  } on api.SessionExpiredException {
    return 'no_auth';
  } catch (_) {
    return 'server_unreachable';
  }
}

Future<void> _writeLastResult(Map<String, dynamic> outcome) async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    await File(
      '${dir.path}/ble_last_result.json',
    ).writeAsString(jsonEncode(outcome));
  } catch (_) {}
}

/// Connects to the backend relay WebSocket and relays GATT traffic until the
/// backend shuts the session down or the timeout expires. `source` records
/// what triggered the sync (shown in the Settings sync history).
Future<Map<String, dynamic>> runRelaySession({
  required Duration timeout,
  String source = 'sync',
}) async {
  final loginProblem = await _renewLogin();
  if (loginProblem != null) {
    return {'status': 'fail', 'reason': loginProblem};
  }
  final wsBase = api.baseUrl.replaceFirst('http', 'ws');
  final wsUrl = '$wsBase/ble/ws?token=${auth.Auth.token}&source=$source';
  final session = _RelaySession(wsUrl, timeout);
  return session.run();
}

/// Runs a watch-control session: connects to the watch and executes the
/// given actions (Wi-Fi hotspot / FTP server toggles) via the backend. The
/// returned outcome carries `controls_results` — one entry per action, with
/// the FTP `address`/`username` on a successful FTP start.
///
/// With `hold: true` the session stays connected afterwards (the watch drops
/// the hotspot when the BLE link goes down); call [releaseWatchTransfer] on
/// the returned handle to run the stop actions and release the watch.
Future<Map<String, dynamic>> runTransferSession({
  required List<Map<String, dynamic>> actions,
  Duration timeout = const Duration(seconds: 150),
}) async {
  final loginProblem = await _renewLogin();
  if (loginProblem != null) {
    return {'status': 'fail', 'reason': loginProblem};
  }
  final wsBase = api.baseUrl.replaceFirst('http', 'ws');
  final wsUrl = '$wsBase/ble/ws?token=${auth.Auth.token}&source=transfer';
  final session = _RelaySession(wsUrl, timeout, controls: actions);
  _transferInFlight = true;
  try {
    return await session.run();
  } finally {
    _transferInFlight = false;
  }
}

/// A live held transfer session (hotspot + FTP running on the watch).
/// [release] runs the given stop actions on the same link and releases the
/// watch; [runMore] runs extra control actions on it without releasing
/// (e.g. the GPX route's file_send during a map install). The handle dies if
/// the session times out or the socket drops.
class ActiveWatchTransfer {
  final _RelaySession _session;

  ActiveWatchTransfer._(this._session);

  /// Whether the underlying session is still alive.
  bool get isAlive => !_session.finished;

  Future<Map<String, dynamic>> release(List<Map<String, dynamic>> actions) {
    return _session.runMore(actions, release: true);
  }

  /// Runs more control actions on the held connection (e.g. extra toggles
  /// while the hotspot is up).
  Future<Map<String, dynamic>> runMore(List<Map<String, dynamic>> actions) {
    return _session.runMore(actions, release: false);
  }
}

/// Starts a held transfer session: runs `actions` (typically hotspot_start +
/// ftp_start) and keeps the watch connected so the hotspot stays up — the
/// watch tears the hotspot down when the BLE link drops, so the session is
/// held open (max 15 min) until [ActiveWatchTransfer.release] is called.
///
/// Resolves with the outcome of the start actions (carrying the FTP
/// `address`/`username`) as soon as the watch confirms them.
Future<Map<String, dynamic>> startHeldWatchTransfer({
  required List<Map<String, dynamic>> actions,
  Duration timeout = const Duration(minutes: 15),
}) async {
  final loginProblem = await _renewLogin();
  if (loginProblem != null) {
    return {'status': 'fail', 'reason': loginProblem};
  }
  final wsBase = api.baseUrl.replaceFirst('http', 'ws');
  final wsUrl = '$wsBase/ble/ws?token=${auth.Auth.token}&source=transfer';
  final session = _RelaySession(wsUrl, timeout, controls: actions, hold: true);
  activeWatchTransfer = ActiveWatchTransfer._(session);
  unawaited(
    session.run().catchError(
      (Object _) => <String, dynamic>{'status': 'fail', 'reason': 'exception'},
    ),
  );
  return session.firstResult.future;
}

/// The live held transfer session, if any (survives screen navigation).
ActiveWatchTransfer? activeWatchTransfer;

/// Set while the adb-triggered map install runs (blocks app-open syncs).
bool _mapInstallRunning = false;

/// Set while any adb-triggered watch session (controls/transfer) runs —
/// the GATT link serves one session at a time.
bool _watchBusy = false;

class _RelaySession {
  final String wsUrl;
  final Duration timeout;

  /// Non-empty: watch-control session — actions run by the backend after
  /// connecting; with [hold] the session stays open for further runs.
  final List<Map<String, dynamic>> controls;
  final bool hold;

  WebSocketChannel? _ws;
  BluetoothDevice? _device;
  final List<StreamSubscription<dynamic>> _subs = [];
  final Map<String, bool> _scanSeen = {}; // mac -> hasName
  Timer? _deadline;
  Timer? _flushTimer;

  /// Battery bound: scanning is the most expensive thing this app does, and
  /// the session deadline can be 20 minutes — don't scan that long for a
  /// watch that isn't advertising.
  Timer? _scanDeadline;
  Completer<Map<String, dynamic>>? _done;
  List<Map<String, dynamic>>? _controlsResults;
  Completer<Map<String, dynamic>>? _runMoreDone;

  final List<Map<String, dynamic>> _pendingNotify = [];
  Future<void> _handling = Future.value();

  bool _finished = false;
  bool _disconnectRequested = false;
  String _phase = 'starting';
  String? _deviceMac;
  int _notifyFrames = 0;
  int _notifyBytes = 0;
  int _framesSent = 0;
  int _fetchOk = 0;
  int _fetchErrors = 0;
  Timer? _phasePublisher;

  _RelaySession(
    this.wsUrl,
    this.timeout, {
    this.controls = const [],
    this.hold = false,
  });

  /// Held sessions: resolves with the first `controls_result` while the
  /// session keeps running.
  final Completer<Map<String, dynamic>> firstResult =
      Completer<Map<String, dynamic>>();

  /// Whether the session has ended (timeout, socket loss, release).
  bool get finished => _finished;

  Future<Map<String, dynamic>> run() async {
    _done = Completer<Map<String, dynamic>>();
    syncPhase.value = _phase;
    // Publish the current phase to the global banner (the server's fetch
    // progress events also flow into _phase).
    _phasePublisher = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!_finished) syncPhase.value = _phase;
    });
    try {
      await CallAlerts.pause();
      final ws = WebSocketChannel.connect(Uri.parse(wsUrl));
      _ws = ws;
      await ws.ready.timeout(const Duration(seconds: 15));
      _log('ws connected');

      ws.stream.listen(
        (frame) {
          final text = frame is String
              ? frame
              : utf8.decode(frame as List<int>);
          _onServerFrame(text);
        },
        onDone: () => _finish(ok: false, reason: 'ws_closed_by_server'),
        onError: (Object e) => _finish(ok: false, reason: 'ws_error:$e'),
      );

      _sendEvent({
        'k': 'hello',
        'platform': Platform.operatingSystem,
        'utc_offset_secs': DateTime.now().timeZoneOffset.inSeconds,
        if (controls.isNotEmpty) ...{'controls': controls, 'hold': hold},
      });

      _subs.add(FlutterBluePlus.scanResults.listen(_onScanResults));
      _deadline = Timer(timeout, () => _finish(ok: false, reason: 'timeout'));

      return await _done!.future;
    } catch (e) {
      _log('run() failed: $e');
      _finish(ok: false, reason: 'exception: $e');
      return await _done!.future;
    } finally {
      _phasePublisher?.cancel();
      // Held sessions outlive their actions — keep the banner up while the
      // watch is still held; otherwise the session is over.
      if (_finished) syncPhase.value = null;
      await _cleanup();
      await CallAlerts.resume();
    }
  }

  // ── server frames ─────────────────────────────────────────────────────────

  void _onServerFrame(String text) {
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      _log('unparseable server frame: $text');
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    // Serialize command handling to preserve order.
    _handling = _handling.then(
      (_) => _handleCommand(decoded),
      onError: (Object e) => _log('command handler error: $e'),
    );
  }

  Future<void> _handleCommand(Map<String, dynamic> cmd) async {
    final id = (cmd['id'] as num?)?.toInt() ?? 0;
    final k = cmd['k'] as String?;
    try {
      switch (k) {
        case 'scan_start':
          await _ensurePermissions();
          _scanSeen.clear();
          await FlutterBluePlus.stopScan();
          await FlutterBluePlus.startScan(
            timeout: null,
            continuousUpdates: true,
          );
          _phase = 'scanning';
          _scanDeadline?.cancel();
          _scanDeadline = Timer(const Duration(seconds: 90), () {
            if (!_finished && _device == null) {
              _finish(ok: false, reason: 'watch_not_found');
            }
          });
          _ack(id, true);
        case 'scan_stop':
          await FlutterBluePlus.stopScan();
          _ack(id, true);
        case 'connect':
          await _connect(cmd['mac'] as String);
          _ack(id, true);
        case 'disconnect_device':
          _disconnectRequested = true;
          await _disconnectDevice();
          _ack(id, true);
        case 'subscribe':
          await _subscribe(cmd['char_uuid'] as String);
          _ack(id, true);
        case 'request_mtu':
          final mtu = (cmd['mtu'] as num).toInt();
          final negotiated = await _requireDevice().requestMtu(mtu);
          _sendEvent({'k': 'mtu', 'mtu': negotiated});
          _ack(id, true);
        case 'write':
          await _write(
            cmd['char_uuid'] as String,
            base64Decode(cmd['data'] as String),
            withoutResponse: cmd['without_response'] == true,
          );
          _ack(id, true);
        case 'controls_result':
          _controlsResults = (cmd['results'] as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .toList();
          final result = {
            'status': 'ok',
            'reason': 'controls_done',
            'controls_results': _controlsResults,
          };
          if (hold) {
            // Held session: the watch stays connected. The first result
            // resolves the caller; later ones resolve `runMore` calls.
            if (!firstResult.isCompleted) {
              firstResult.complete(result);
            } else if (_runMoreDone != null && !_runMoreDone!.isCompleted) {
              _runMoreDone!.complete(result);
            }
          } else {
            _finish(ok: true, reason: 'controls_done');
          }
        case 'shutdown':
          final reason = cmd['reason'] ?? '';
          _finish(ok: reason == 'session_complete', reason: 'shutdown:$reason');
        case 'session_busy':
          _finish(ok: false, reason: 'watch_busy');
        case 'progress':
          // Server-side detail for the global sync banner, e.g.
          // "fetching Hrv (round 2)". Older servers never send it.
          final text = cmd['text'] as String?;
          if (text != null && text.isNotEmpty) {
            _phase = text;
            if (!_finished) syncPhase.value = _phase;
          }
        case 'session_summary':
          // Server-side truth: a session can settle cleanly while every fetch
          // failed (watch not answering) — carry the counts into the outcome.
          _fetchOk = (cmd['fetch_ok'] as num?)?.toInt() ?? 0;
          _fetchErrors = (cmd['fetch_errors'] as num?)?.toInt() ?? 0;
        default:
          _log('unknown command: $k');
          _ack(id, false, error: 'unknown command');
      }
    } catch (e) {
      _log('command $k failed: $e');
      _ack(id, false, error: '$e');
    }
  }

  Future<void> _ensurePermissions() async {
    if (!Platform.isAndroid) return;
    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
  }

  // ── GATT ──────────────────────────────────────────────────────────────────

  Future<void> _connect(String mac) async {
    await _disconnectDevice();
    await FlutterBluePlus.stopScan();
    _disconnectRequested = false;
    final device = BluetoothDevice.fromId(mac);
    _deviceMac = mac;
    _phase = 'connecting';

    // The stream emits the current (disconnected) state immediately; only
    // react to disconnections once the connection has been established.
    var established = false;
    _subs.add(
      device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected &&
            established &&
            !_finished) {
          if (_disconnectRequested) {
            // The backend asked for this release; the shutdown command will
            // end the session with an ok status.
            return;
          }
          _sendEvent({'k': 'disconnected', 'reason': 'gatt_disconnected'});
          _finish(ok: false, reason: 'device_disconnected');
        }
      }),
    );

    await device.connect(autoConnect: false, mtu: null);
    established = true;
    _device = device;
    _phase = 'connected';
    await kv.setString(kWatchMacKey, mac);

    device.cancelWhenDisconnected(
      device.mtu.listen((mtu) => _sendEvent({'k': 'mtu', 'mtu': mtu})),
    );

    _sendEvent({'k': 'connected', 'mtu': null});

    final services = await device.discoverServices();
    _sendEvent({
      'k': 'services',
      'services': [
        for (final s in services)
          {
            'uuid': s.uuid.str,
            'characteristics': [
              for (final c in s.characteristics)
                {
                  'uuid': c.uuid.str,
                  'read': c.properties.read,
                  'write': c.properties.write,
                  'write_without_response': c.properties.writeWithoutResponse,
                  'notify': c.properties.notify,
                  'indicate': c.properties.indicate,
                },
            ],
          },
      ],
    });
  }

  Future<void> _subscribe(String charUuid) async {
    final char = _findCharacteristic(charUuid);
    if (char == null) {
      throw StateError('characteristic not found: $charUuid');
    }
    await char.setNotifyValue(true);
    final sub = char.onValueReceived.listen((value) {
      _pendingNotify.add({'char_uuid': charUuid, 'data': base64Encode(value)});
      _notifyFrames += 1;
      _notifyBytes += value.length;
    });
    _device?.cancelWhenDisconnected(sub);
    _subs.add(sub);
    _phase = 'subscribed';
    _ensureFlushTimer();
  }

  Future<void> _write(
    String charUuid,
    List<int> data, {
    required bool withoutResponse,
  }) async {
    final char = _findCharacteristic(charUuid);
    if (char == null) {
      throw StateError('characteristic not found: $charUuid');
    }
    // Honor the requested mode when the characteristic supports it; otherwise
    // fall back to the other mode. Characteristics with no advertised write
    // properties (e.g. the Huami auth char, which is indicate-only in its
    // property bits but still accepts writes) get a plain with-response write.
    final useWithoutResponse = withoutResponse
        ? (char.properties.writeWithoutResponse || !char.properties.write)
        : (!char.properties.write && char.properties.writeWithoutResponse);
    await char.write(data, withoutResponse: useWithoutResponse);
  }

  BluetoothCharacteristic? _findCharacteristic(String uuid) {
    final wanted = Guid(uuid).str128;
    for (final s in _device?.servicesList ?? []) {
      for (final c in s.characteristics) {
        if (c.uuid.str128 == wanted) return c;
      }
    }
    return null;
  }

  BluetoothDevice _requireDevice() {
    final d = _device;
    if (d == null) throw StateError('no device connected');
    return d;
  }

  void _onScanResults(List<ScanResult> results) {
    // fbp re-emits the full result list continuously; forward each MAC once
    // (plus a refresh when a name shows up) so the relay stays quiet.
    for (final r in results) {
      final mac = r.device.remoteId.str;
      final name = r.advertisementData.advName;
      final seen = _scanSeen[mac];
      if (seen != null && (name.isEmpty || seen)) continue;
      _scanSeen[mac] = name.isNotEmpty;
      _sendEvent({
        'k': 'scan_result',
        'mac': mac,
        'name': name.isEmpty ? null : name,
        'rssi': r.rssi,
      });
    }
  }

  // ── plumbing ──────────────────────────────────────────────────────────────

  void _ensureFlushTimer() {
    if (_flushTimer != null) return;
    _flushTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (_pendingNotify.isEmpty || _finished) return;
      final items = List<Map<String, dynamic>>.from(_pendingNotify);
      _pendingNotify.clear();
      _sendEvent({'k': 'notify_batch', 'items': items});
    });
  }

  Future<void> _disconnectDevice() async {
    try {
      await _device?.disconnect();
    } catch (_) {}
    _device = null;
  }

  void _ack(int id, bool ok, {String? error}) {
    _sendEvent({
      'k': 'cmd_result',
      'id': id,
      'ok': ok,
      if (error != null) 'error': error,
    });
  }

  void _sendEvent(Map<String, dynamic> evt) {
    if (_finished) return;
    final ws = _ws;
    if (ws == null) return;
    try {
      ws.sink.add(jsonEncode({'t': 'evt', ...evt}));
      _framesSent += 1;
    } catch (e) {
      _log('send failed: $e');
    }
  }

  void _log(String msg) {
    debugPrint('$_tag: $msg');
    _sendEvent({'k': 'log', 'msg': msg});
  }

  void _finish({required bool ok, required String reason}) {
    if (_finished || _done == null || _done!.isCompleted) return;
    _finished = true;
    // A held session outlives its actions — release the watch-busy block
    // only when the BLE link itself is gone.
    _watchBusy = false;
    final status = switch (ok) {
      false => 'fail',
      true => _fetchErrors > 0 ? 'degraded' : 'ok',
    };
    final outcome = {
      'status': status,
      'reason': reason,
      'phase': _phase,
      'device': _deviceMac,
      'notify_frames': _notifyFrames,
      'notify_bytes': _notifyBytes,
      'frames_sent': _framesSent,
      if (_fetchOk > 0 || _fetchErrors > 0) ...{
        'fetch_ok': _fetchOk,
        'fetch_errors': _fetchErrors,
      },
      if (_controlsResults != null) 'controls_results': _controlsResults,
      'finished_at': DateTime.now().toUtc().toIso8601String(),
    };
    if (hold && !firstResult.isCompleted) {
      // The session died before the actions finished — still resolve the
      // caller so the UI does not hang.
      firstResult.complete(outcome);
    }
    if (_runMoreDone != null && !_runMoreDone!.isCompleted) {
      _runMoreDone!.complete(outcome);
    }
    _done!.complete(outcome);
  }

  /// Held sessions: run more control actions on the live connection.
  /// With `release: true` the watch is released once they complete.
  Future<Map<String, dynamic>> runMore(
    List<Map<String, dynamic>> actions, {
    bool release = false,
  }) {
    if (_finished) {
      return Future.value({'status': 'fail', 'reason': 'session_ended'});
    }
    _runMoreDone = Completer<Map<String, dynamic>>();
    _sendEvent({'k': 'controls_run', 'actions': actions, 'release': release});
    return _runMoreDone!.future;
  }

  Future<void> _cleanup() async {
    _deadline?.cancel();
    _flushTimer?.cancel();
    _scanDeadline?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _disconnectDevice();
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    try {
      await _ws?.sink.close();
    } catch (_) {}
  }

  static const _tag = 'MontBLE';
}
