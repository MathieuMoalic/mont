import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../api.dart' as api;
import '../map_tiles.dart';

/// The server refuses larger areas.
const int kMaxAreaTiles = 100;

/// Between a countryside tile (0.2 MB) and a city one (1.6 MB).
const double _averageTileMb = 0.75;

/// Lets the user choose squares of the watch's map grid. Pops with the chosen
/// tiles.
class WatchAreaScreen extends StatefulWidget {
  const WatchAreaScreen({
    super.key,
    required this.uploaded,
    required this.initial,
    required this.confirmLabel,
  });

  /// Tiles already on the watch.
  final Set<TileXY> uploaded;
  final Set<TileXY> initial;
  final String confirmLabel;

  @override
  State<WatchAreaScreen> createState() => _WatchAreaScreenState();
}

class _WatchAreaScreenState extends State<WatchAreaScreen> {
  final MapController _map = MapController();
  late final Set<TileXY> _selected = widget.initial.difference(widget.uploaded);
  late final Future<(LatLng, double)> _start = _startPosition();

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  Future<(LatLng, double)> _startPosition() async {
    final known = widget.initial.firstOrNull;
    if (known != null) return (tileCorner(known.$1, known.$2), 9.0);
    try {
      return await _lastRunStart().timeout(const Duration(seconds: 5));
    } catch (_) {
      final uploaded = widget.uploaded.firstOrNull;
      return uploaded != null
          ? (tileCorner(uploaded.$1, uploaded.$2), 9.0)
          : (const LatLng(50, 10), 4.0);
    }
  }

  Future<(LatLng, double)> _lastRunStart() async {
    final runs = await api.listRuns();
    final outdoor = runs.where((r) => !r.treadmill).toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final route = (await api.getRun(outdoor.first.id)).route;
    return (LatLng(route.first.lat, route.first.lon), 9.0);
  }

  void _tell(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  void _toggle(TileXY tile) {
    if (_selected.contains(tile)) {
      setState(() => _selected.remove(tile));
    } else if (_selected.length >= kMaxAreaTiles) {
      _tell('At most $kMaxAreaTiles squares at a time');
    } else {
      setState(() => _selected.add(tile));
    }
  }

  void _selectVisible() {
    final bounds = _map.camera.visibleBounds;
    final visible = tilesBetween(
      bounds.northWest,
      bounds.southEast,
    ).where((t) => !widget.uploaded.contains(t)).toSet();
    final total = _selected.union(visible);
    if (total.length > kMaxAreaTiles) {
      _tell(
        'That would be ${total.length} squares, at most $kMaxAreaTiles '
        'at a time. Zoom in.',
      );
    } else if (total.length == _selected.length) {
      _tell('Everything here is already selected or on the watch');
    } else {
      setState(() => _selected.addAll(visible));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Choose an area'),
        actions: [
          if (_selected.isNotEmpty)
            TextButton(
              onPressed: () => setState(_selected.clear),
              child: const Text('Clear'),
            ),
        ],
      ),
      body: FutureBuilder(
        future: _start,
        builder: (context, snapshot) {
          final start = snapshot.data;
          if (start == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: start.$1,
              initialZoom: start.$2,
              minZoom: 3,
              maxZoom: 17,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
              onTap: (_, point) => _toggle(tileAt(point)),
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'eu.matmoa.mont',
              ),
              _TileGrid(selected: _selected, uploaded: widget.uploaded),
            ],
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _selected.isEmpty
                    ? 'Tap squares. Green ones are on the watch.'
                    : '${_selected.length} '
                          '${_selected.length == 1 ? 'square' : 'squares'}, '
                          'roughly '
                          '${(_selected.length * _averageTileMb).ceil()} MB',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _selectVisible,
                      child: const Text('Select visible'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _selected.isEmpty
                          ? null
                          : () => Navigator.of(context).pop(_selected),
                      child: Text(widget.confirmLabel),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TileGrid extends StatelessWidget {
  const _TileGrid({required this.selected, required this.uploaded});

  final Set<TileXY> selected;
  final Set<TileXY> uploaded;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(
      size: Size.infinite,
      painter: _TileGridPainter(
        camera: MapCamera.of(context),
        selected: {...selected},
        uploaded: uploaded,
      ),
    ),
  );
}

class _TileGridPainter extends CustomPainter {
  const _TileGridPainter({
    required this.camera,
    required this.selected,
    required this.uploaded,
  });

  /// The theme's primary is too pale on the light map in dark mode.
  static const Color _selectedColor = Colors.deepPurple;

  /// Below this the squares are too small to tap.
  static const double _minGridZoom = 7;

  final MapCamera camera;
  final Set<TileXY> selected;
  final Set<TileXY> uploaded;

  Rect _rect(TileXY tile) => Rect.fromPoints(
    camera.latLngToScreenOffset(tileCorner(tile.$1, tile.$2)),
    camera.latLngToScreenOffset(tileCorner(tile.$1 + 1, tile.$2 + 1)),
  );

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final onWatch = Paint()..color = Colors.green.withValues(alpha: 0.35);
    for (final tile in uploaded.difference(selected)) {
      canvas.drawRect(_rect(tile), onWatch);
    }
    final fill = Paint()..color = _selectedColor.withValues(alpha: 0.4);
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = _selectedColor;
    for (final tile in selected) {
      canvas
        ..drawRect(_rect(tile), fill)
        ..drawRect(_rect(tile), border);
    }
    if (camera.zoom < _minGridZoom) return;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.black45;
    final bounds = camera.visibleBounds;
    for (final tile in tilesBetween(bounds.northWest, bounds.southEast)) {
      canvas.drawRect(_rect(tile), line);
    }
  }

  @override
  bool shouldRepaint(_TileGridPainter old) =>
      old.camera != camera ||
      old.uploaded != uploaded ||
      old.selected.length != selected.length ||
      !old.selected.containsAll(selected);
}
