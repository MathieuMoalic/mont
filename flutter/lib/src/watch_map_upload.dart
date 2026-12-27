import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'api.dart' as api;
import 'map_tiles.dart';
import 'platform/ble_relay.dart' as ble_relay;
import 'watch_actions.dart';
import 'watch_map_install.dart';

typedef GpxFile = ({List<int> bytes, String name});

typedef MapBuildSettings = ({
  String style,
  double bufferKm,
  double overlapDegrees,
});

enum MapUploadStep { idle, building, installing, sendingRoute }

/// Builds map tiles and transfers them to the watch. Lives outside the screen
/// so that leaving it doesn't stop the work.
class WatchMapUpload extends ChangeNotifier {
  WatchMapUpload({this.pollInterval = const Duration(seconds: 1)});

  static final WatchMapUpload instance = WatchMapUpload();

  static const _maxPollFailures = 60;

  final Duration pollInterval;

  GpxFile? _gpx;
  Set<TileXY>? _area;
  MapUploadStep _step = MapUploadStep.idle;
  String? _error;
  String? _success;
  final List<String> _logs = [];

  String? _builtJob;
  MapBuildSettings? _builtSettings;
  Uint8List? _zip;
  bool _routeSent = false;

  GpxFile? get gpx => _gpx;

  /// The tiles chosen on the map, instead of a route.
  Set<TileXY>? get area => _area;
  bool get hasSource => _gpx != null || _area != null;
  MapUploadStep get step => _step;
  bool get busy => _step != MapUploadStep.idle;
  String? get error => _error;
  String? get success => _success;
  List<String> get logs => List.unmodifiable(_logs);
  bool get hasBuild => _builtJob != null || _zip != null;

  String get _routeName =>
      _gpx!.name.replaceFirst(RegExp(r'\.gpx$', caseSensitive: false), '');

  void pick(GpxFile gpx) => _setSource(gpx: gpx);

  void pickArea(Set<TileXY> tiles) => _setSource(area: tiles);

  void _setSource({GpxFile? gpx, Set<TileXY>? area}) {
    if (busy) return;
    _gpx = gpx;
    _area = area;
    _error = null;
    _success = null;
    _routeSent = false;
    _logs.clear();
    _forgetBuild();
    notifyListeners();
  }

  void _forgetBuild() {
    _builtJob = null;
    _builtSettings = null;
    _zip = null;
  }

  Future<void> build(MapBuildSettings settings, {bool refreshOsm = false}) =>
      _run(() async {
        await _build(settings, refreshOsm);
        _success = 'Tiles built';
      });

  /// Builds the tiles unless they already are, then sends them, after the route
  /// if there is one.
  Future<void> upload(
    MapBuildSettings settings, {
    bool refreshOsm = false,
    bool resendAll = false,
  }) => _run(() async {
    _setStep(MapUploadStep.building);
    if (resendAll) await WatchMapInstaller.forgetUploadedTiles();
    if (!hasBuild || _builtSettings != settings || refreshOsm) {
      await _build(settings, refreshOsm);
    }
    _setStep(MapUploadStep.installing);
    final gpx = _gpx;
    await WatchMapInstaller.installFromZip(
      zipBytes: await _downloadZip(),
      routeBytes: gpx == null || _routeSent
          ? null
          : Uint8List.fromList(gpx.bytes),
      routeName: gpx == null ? '' : _routeName,
      onRouteSent: () => _routeSent = true,
      log: _log,
    );
    _success = gpx == null
        ? 'The map is on the watch'
        : 'Route and map are on the watch';
    _routeSent = false;
  });

  Future<void> sendRoute() => _run(() async {
    if (_gpx == null) throw Exception('Pick a route first');
    _setStep(MapUploadStep.sendingRoute);
    _log('Sending route over Bluetooth…');
    checkWatchActions(
      await ble_relay.runTransferSession(
        actions: [
          {
            'k': 'file_send',
            'name': _routeName,
            'data': base64Encode(_gpx!.bytes),
          },
        ],
      ),
    );
    _success = 'Route sent, check the routes list on the watch';
  });

  /// The built ZIP, or null after an error (see [error]).
  Future<Uint8List?> zip() async {
    try {
      return await _downloadZip();
    } catch (e) {
      _error = _describe(e);
      notifyListeners();
      return null;
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (busy || !hasSource) return;
    _error = null;
    _success = null;
    try {
      await work();
    } catch (e) {
      _error = _describe(e);
      _logs.add('Error: $_error');
    } finally {
      _setStep(MapUploadStep.idle);
    }
  }

  static String _describe(Object e) => e is PlatformException
      ? e.message ?? e.code
      : '$e'.replaceFirst(RegExp('^Exception: '), '');

  Future<void> _build(MapBuildSettings settings, bool refreshOsm) async {
    _forgetBuild();
    _logs.clear();
    _setStep(MapUploadStep.building);
    final area = _area;
    final jobId = area != null
        ? await api.startAreaMapJob(
            area,
            style: settings.style,
            bufferKm: settings.bufferKm,
            overlapDegrees: settings.overlapDegrees,
            refreshOsm: refreshOsm,
          )
        : await api.startMapJob(
            _gpx!.bytes,
            _gpx!.name,
            style: settings.style,
            bufferKm: settings.bufferKm,
            overlapDegrees: settings.overlapDegrees,
            refreshOsm: refreshOsm,
          );
    var failures = 0;
    while (true) {
      final Map<String, dynamic>? job;
      try {
        job = await api.getMapJob(jobId);
        failures = 0;
      } on api.SessionExpiredException {
        rethrow;
      } catch (e) {
        failures += 1;
        if (failures >= _maxPollFailures) rethrow;
        await Future<void>.delayed(pollInterval);
        continue;
      }
      if (job == null) {
        throw Exception('The server restarted during the build. Try again.');
      }
      _logs
        ..clear()
        ..addAll((job['logs'] as List? ?? const []).map((e) => '$e'));
      notifyListeners();
      if (job['status'] == 'error') {
        throw Exception('Building the map failed: ${job['error']}');
      }
      if (job['status'] == 'done') break;
      await Future<void>.delayed(pollInterval);
    }
    _builtJob = jobId;
    _builtSettings = settings;
  }

  Future<Uint8List> _downloadZip() async {
    final cached = _zip;
    if (cached != null) return cached;
    final jobId = _builtJob;
    if (jobId == null) throw Exception('Build the tiles first');
    if (await api.getMapJob(jobId) == null) {
      _forgetBuild();
      throw Exception('The server no longer has the built tiles. Try again.');
    }
    return _zip = await api.downloadMapZip(jobId);
  }

  void _setStep(MapUploadStep step) {
    _step = step;
    notifyListeners();
  }

  void _log(String line) {
    _logs.add(line);
    notifyListeners();
  }
}
