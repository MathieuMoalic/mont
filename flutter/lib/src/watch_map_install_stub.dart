/// Stub for platforms without the map installer (web).
library;

import 'package:flutter/foundation.dart' show Uint8List;

import 'map_tiles.dart';

class WatchMapInstaller {
  static bool get isSupported => false;

  static Future<Set<TileXY>> uploadedTiles() async => {};

  static Future<void> forgetUploadedTiles() async {}

  static Future<void> installFromZip({
    required Uint8List zipBytes,
    required Uint8List? routeBytes,
    required String routeName,
    required void Function(String line) log,
    void Function()? onRouteSent,
  }) async =>
      throw UnsupportedError('Map install not supported on this platform');
}
