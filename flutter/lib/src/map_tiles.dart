import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// One square of the watch's map grid (Web Mercator, zoom 11).
typedef TileXY = (int x, int y);

const int _side = 1 << 11;
const double _maxLatitude = 85.05112878;

TileXY tileAt(LatLng point) {
  final lat = point.latitude.clamp(-_maxLatitude, _maxLatitude) * math.pi / 180;
  final x = (point.longitude + 180) / 360 * _side;
  final y =
      (1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * _side;
  return (
    x.floor().clamp(0, _side - 1).toInt(),
    y.floor().clamp(0, _side - 1).toInt(),
  );
}

/// The north-west corner of a tile.
LatLng tileCorner(int x, int y) {
  final n = math.pi * (1 - 2 * y / _side);
  final lat = math.atan((math.exp(n) - math.exp(-n)) / 2) * 180 / math.pi;
  return LatLng(lat, x / _side * 360 - 180);
}

/// Every tile that touches the rectangle between the two corners.
List<TileXY> tilesBetween(LatLng northWest, LatLng southEast) {
  final (x0, y0) = tileAt(northWest);
  final (x1, y1) = tileAt(southEast);
  return [
    for (var x = x0; x <= x1; x++)
      for (var y = y0; y <= y1; y++) (x, y),
  ];
}
