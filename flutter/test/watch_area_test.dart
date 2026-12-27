import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:mont/src/map_tiles.dart';
import 'package:mont/src/views/watch_area_screen.dart';

void main() {
  test('tiles match the grid of the server', () {
    expect(tileAt(const LatLng(50.06, 19.93)), (1137, 694));
    expect(tileAt(const LatLng(-33.87, 151.21)), (1884, 1228));
    for (final (x, y) in [(1137, 694), (0, 0), (2046, 2046)]) {
      final nw = tileCorner(x, y);
      final se = tileCorner(x + 1, y + 1);
      final center = LatLng(
        (nw.latitude + se.latitude) / 2,
        (nw.longitude + se.longitude) / 2,
      );
      expect(tileAt(center), (x, y));
    }
    expect(tilesBetween(const LatLng(50.1, 19.9), const LatLng(49.9, 20.1)), [
      (1137, 693),
      (1137, 694),
      (1137, 695),
      (1138, 693),
      (1138, 694),
      (1138, 695),
    ]);
  });

  Future<Set<TileXY>? Function()> open(
    WidgetTester tester, {
    Set<TileXY> uploaded = const {},
  }) async {
    Set<TileXY>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await Navigator.of(context).push(
              MaterialPageRoute<Set<TileXY>>(
                builder: (_) => WatchAreaScreen(
                  uploaded: uploaded,
                  initial: const {(1137, 694)},
                  confirmLabel: 'Upload',
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return () => result;
  }

  Offset screenPosition(WidgetTester tester, TileXY tile) {
    final camera = MapCamera.of(tester.element(find.byType(TileLayer)));
    final corner = camera.latLngToScreenOffset(tileCorner(tile.$1, tile.$2));
    return tester.getTopLeft(find.byType(FlutterMap)) +
        corner +
        const Offset(20, 20);
  }

  testWidgets('tapping squares selects and deselects them', (tester) async {
    final result = await open(tester);
    expect(find.text('1 square, roughly 1 MB'), findsOneWidget);
    for (final tile in [(1138, 694), (1137, 695), (1137, 694)]) {
      await tester.tapAt(screenPosition(tester, tile));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('2 squares, roughly 2 MB'), findsOneWidget);
    await tester.tap(find.text('Upload'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(result(), {(1138, 694), (1137, 695)});
  });

  testWidgets('selecting the visible area skips tiles on the watch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final result = await open(tester, uploaded: {(1138, 694)});
    await tester.tap(find.text('Select visible'));
    await tester.pump();
    await tester.tap(find.text('Upload'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(result(), contains((1137, 695)));
    expect(result(), isNot(contains((1138, 694))));
  });

  testWidgets('an area over the limit is refused', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester);
    await tester.tap(find.text('Select visible'));
    await tester.pump();
    expect(find.textContaining('at most 100 at a time'), findsOneWidget);
    expect(find.text('1 square, roughly 1 MB'), findsOneWidget);
  });

  testWidgets('tiles that reached the watch are no longer selected', (
    tester,
  ) async {
    await open(tester, uploaded: {(1137, 694)});
    expect(
      find.text('Tap squares. Green ones are on the watch.'),
      findsOneWidget,
    );
  });
}
