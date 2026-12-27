import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/foundation.dart'
    show TargetPlatform, Uint8List, defaultTargetPlatform, kIsWeb;

import 'ble/ble_relay_io.dart' as ble_relay;
import 'map_tiles.dart';
import 'platform/kv_store.dart' as kv;
import 'platform/watch_wifi.dart';
import 'watch_actions.dart';
import 'watch_hotspot.dart';

const String _mapsDir = '/mnt/data/map/res/scl';

/// Checksums of the tiles already uploaded to the watch, by tile path.
class UploadedTiles {
  UploadedTiles._(this._key, this._checksums);

  final String _key;
  final Map<String, int> _checksums;

  static Future<UploadedTiles> load() async {
    final mac = await kv.getString(ble_relay.kWatchMacKey);
    final key = 'watch_map_tiles_${mac ?? ''}';
    var checksums = <String, int>{};
    try {
      final saved = await kv.getString(key);
      if (saved != null) {
        checksums = (jsonDecode(saved) as Map<String, dynamic>)
            .cast<String, int>();
      }
    } catch (_) {
      checksums = {};
    }
    return UploadedTiles._(key, checksums);
  }

  bool contains(MapTile tile) => _checksums[tile.name] == tile.checksum;

  Set<TileXY> get positions => {
    for (final name in _checksums.keys)
      if (RegExp(r'^11/(\d+)/(\d+)\.img$').firstMatch(name) case final m?)
        (int.parse(m[1]!), int.parse(m[2]!)),
  };

  Future<void> add(MapTile tile) {
    _checksums[tile.name] = tile.checksum;
    return _save();
  }

  Future<void> clear() {
    _checksums.clear();
    return _save();
  }

  Future<void> _save() => kv.setString(_key, jsonEncode(_checksums));
}

/// One `11/<x>/<y>.img` file of a map ZIP.
class MapTile {
  MapTile(this.name, this.bytes) : checksum = getCrc32(bytes);

  final String name;
  final List<int> bytes;
  final int checksum;
}

/// Installs a built map ZIP onto the watch:
///
/// send the GPX route + start the watch hotspot + FTP over BLE (held
/// session; the route goes first, while the FTP server is still off) → join
/// the watch's Wi-Fi from the phone → FTP-upload the tiles the watch doesn't
/// have yet → stop hotspot + FTP and release the watch. When the watch has
/// every tile, only the route is sent.
///
/// Throws with a user-presentable message on the first failing step.
class WatchMapInstaller {
  /// The watch only keeps the hotspot up while our BLE link is alive, and
  /// ColorOS bounces the phone off no-internet networks — so the join uses
  /// an app-held network and the session is held until Stop.
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The tiles this app uploaded to the watch.
  static Future<Set<TileXY>> uploadedTiles() async =>
      (await UploadedTiles.load()).positions;

  /// Makes the next install upload every tile.
  static Future<void> forgetUploadedTiles() async =>
      (await UploadedTiles.load()).clear();

  /// [routeBytes] is null when the watch already has the route.
  static Future<void> installFromZip({
    required Uint8List zipBytes,
    required Uint8List? routeBytes,
    required String routeName,
    required void Function(String line) log,
    void Function()? onRouteSent,
  }) async {
    final tiles = [
      for (final entry in ZipDecoder().decodeBytes(zipBytes))
        if (entry.isFile) MapTile(entry.name, entry.content as List<int>),
    ];
    final uploaded = await UploadedTiles.load();
    final pending = tiles.where((t) => !uploaded.contains(t)).toList();
    final sendRoute = {
      if (routeBytes != null) ...{
        'k': 'file_send',
        'name': routeName,
        'data': base64Encode(routeBytes),
      },
    };

    if (pending.isEmpty) {
      log('The watch already has all ${tiles.length} tiles');
      if (routeBytes != null) {
        log('Sending route over Bluetooth…');
        checkWatchActions(
          await ble_relay.runTransferSession(actions: [sendRoute]),
        );
        onRouteSent?.call();
        log('Route sent ✓');
      }
      return;
    }
    log('${pending.length} of ${tiles.length} tiles to upload');

    final hotspot = await WatchHotspot.load();
    String? netId;
    try {
      log('Connecting to the watch (about 20 s)…');
      final results = checkWatchActions(
        await ble_relay.startHeldWatchTransfer(
          actions: [
            if (routeBytes != null) sendRoute,
            {
              'k': 'hotspot_start',
              'ssid': hotspot.ssid,
              'password': hotspot.password,
            },
            {'k': 'ftp_start', 'root_dir': '/mnt/data'},
          ],
        ),
        onOk: (r) {
          if (r['kind'] == 'file_send') onRouteSent?.call();
        },
      );
      final (host, port, user) = _ftpAddress(results);
      // On a new install the watch is only known once connected.
      final uploadedToWatch = await UploadedTiles.load();
      log('Watch ready, FTP at $host:$port');

      log(
        hotspot.joinedBefore
            ? 'Joining the watch Wi-Fi…'
            : 'Joining the watch Wi-Fi. Android may ask once: choose '
                  '"Wireless Settings" if it is offered, then '
                  '"${hotspot.ssid}".',
      );
      netId = await WatchWifi.join(
        ssid: hotspot.ssid,
        password: hotspot.password,
      );
      await hotspot.markJoined();
      log('Connected to "${hotspot.ssid}"');

      await uploadTiles(
        netId: netId,
        host: host,
        port: port,
        user: user,
        tiles: pending,
        onUploaded: uploadedToWatch.add,
        log: log,
      );
    } finally {
      await _cleanup(netId: netId, log: log);
    }
  }

  /// Uploads [tiles] over FTP. OEM Wi-Fi assistants drop no-internet hotspots
  /// seconds after joining and the native side re-requests the network, so a
  /// failure reconnects and carries on with the tiles still missing.
  static Future<void> uploadTiles({
    required String netId,
    required String host,
    required int port,
    required String user,
    required List<MapTile> tiles,
    required Future<void> Function(MapTile tile) onUploaded,
    required void Function(String line) log,
    Duration retryDelay = const Duration(seconds: 3),
  }) async {
    const maxFailuresInARow = 3;
    final tempDir = await Directory.systemTemp.createTemp('map_install');
    final left = [...tiles];
    var failures = 0;
    try {
      while (left.isNotEmpty) {
        String? ftpId;
        try {
          ftpId = await WatchWifi.ftpConnect(
            netId: netId,
            host: host,
            port: port,
            user: user,
            password: '',
          );
          while (left.isNotEmpty) {
            final tile = left.first;
            final number = tiles.length - left.length + 1;
            log('Uploading ${tile.name} ($number/${tiles.length})…');
            final remotePath = '$_mapsDir/${tile.name}';
            // The watch's FTP only stores into directories that exist.
            await WatchWifi.ftpMkdirs(
              ftpId: ftpId,
              path: remotePath.substring(0, remotePath.lastIndexOf('/')),
            );
            final file = File('${tempDir.path}/tile.img');
            await file.writeAsBytes(tile.bytes, flush: true);
            await WatchWifi.ftpUpload(
              ftpId: ftpId,
              localPath: file.path,
              remotePath: remotePath,
            );
            await onUploaded(tile);
            left.removeAt(0);
            failures = 0;
          }
        } catch (e) {
          failures += 1;
          log('Upload interrupted: $e');
          if (failures >= maxFailuresInARow) {
            final problem = e is PlatformException ? e.message ?? e.code : e;
            throw Exception(
              'Wi-Fi transfer failed with ${left.length} of '
              '${tiles.length} tiles left: $problem. '
              'If it keeps failing, disable mobile data during the transfer.',
            );
          }
          await Future<void>.delayed(retryDelay);
          log('Reconnecting…');
        } finally {
          if (ftpId != null) {
            try {
              await WatchWifi.ftpClose(ftpId);
            } catch (_) {}
          }
        }
      }
      log('Uploaded ${tiles.length} tiles ✓');
    } finally {
      await tempDir.delete(recursive: true);
    }
  }

  static (String, int, String) _ftpAddress(List<Map<String, dynamic>> results) {
    for (final r in results) {
      final address = r['address'] as String?;
      if (address == null) continue;
      final uri = Uri.parse(
        address.startsWith('ftp://') ? address : 'ftp://$address',
      );
      return (
        uri.host,
        uri.hasPort ? uri.port : 21,
        r['username'] as String? ?? 'anonymous',
      );
    }
    throw Exception('Watch did not report an FTP address');
  }

  /// Best-effort cleanup: stop hotspot + FTP over the held BLE link, then
  /// release the watch and the Wi-Fi network.
  static Future<void> _cleanup({
    required String? netId,
    required void Function(String) log,
  }) async {
    try {
      final transfer = ble_relay.activeWatchTransfer;
      if (transfer != null && transfer.isAlive) {
        await transfer.release([
          {'k': 'ftp_stop'},
          {'k': 'hotspot_stop'},
        ]);
        log('Watch hotspot and FTP stopped');
      }
    } catch (e) {
      log(
        'Watch release failed: $e (the hotspot also goes down on the 15 min cap)',
      );
    }
    try {
      if (netId != null) await WatchWifi.leave(netId);
    } catch (_) {}
  }
}
