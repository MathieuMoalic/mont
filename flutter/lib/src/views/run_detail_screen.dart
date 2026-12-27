import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart' as api;
import '../lap_splits.dart';
import '../models.dart';
import '../platform/file_saver.dart' show saveFile;
import '../watch_map_upload.dart';
import 'hr_zones_card.dart';
import 'settings_screen.dart';
import 'watch_maps_screen.dart';

class RunDetailScreen extends StatefulWidget {
  const RunDetailScreen({super.key, required this.runId});

  final int runId;

  @override
  State<RunDetailScreen> createState() => _RunDetailScreenState();
}

class _RunDetailScreenState extends State<RunDetailScreen> {
  RunDetail? _run;
  bool _loading = true;
  String? _error;
  int _smoothing = kSmoothingDefault;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final run = await api.getRun(widget.runId);
      if (!mounted) return;
      setState(() {
        _run = run;
        _smoothing = prefs.getInt(kSmoothingKey) ?? kSmoothingDefault;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  String _gpxName(RunDetail run) =>
      'Run ${run.startedAt.toLocal().toString().substring(0, 10)} '
      '${(run.distanceM / 1000).toStringAsFixed(1)} km.gpx';

  void _showProblem(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _sendToWatch(RunDetail run) async {
    try {
      final gpx = await api.getRunGpx(run.id);
      if (!mounted) return;
      if (WatchMapUpload.instance.busy) {
        _showProblem('Another route is being sent to the watch');
        return;
      }
      WatchMapUpload.instance.pick((bytes: gpx, name: _gpxName(run)));
      await Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const WatchMapsScreen()));
    } catch (e) {
      if (mounted) _showProblem('Could not load the route: $e');
    }
  }

  Future<void> _exportGpx(RunDetail run) async {
    try {
      final gpx = await api.getRunGpx(run.id);
      await saveFile(gpx, _gpxName(run), mimeType: 'application/gpx+xml');
    } catch (e) {
      if (mounted) _showProblem('Export failed: $e');
    }
  }

  String _formatDuration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0)
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  Widget _statCard(String label, String value) => Card(
    margin: const EdgeInsets.all(4),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        ],
      ),
    ),
  );

  Widget _statsWrap(RunDetail run) {
    final pace = run.distanceM > 0
        ? () {
            final sPerKm = run.durationS / (run.distanceM / 1000);
            final m = sPerKm ~/ 60;
            final s = (sPerKm % 60).round();
            return "$m'${s.toString().padLeft(2, '0')}\"";
          }()
        : '--';
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Wrap(
        alignment: WrapAlignment.center,
        children: [
          _statCard(
            'Distance',
            '${(run.distanceM / 1000).toStringAsFixed(2)} km',
          ),
          _statCard('Duration', _formatDuration(run.durationS)),
          _statCard('Pace', pace),
          if (run.elevationGainM != null)
            _statCard('Elevation', '+${run.elevationGainM!.round()} m'),
          if (run.avgHr != null) _statCard('Avg HR', '${run.avgHr} bpm'),
          if (run.calories != null)
            _statCard('Calories', '${run.calories} kcal'),
          if (run.avgCadence != null)
            _statCard('Avg Cadence', '${run.avgCadence} spm'),
          if (run.avgStrideM != null)
            _statCard('Avg Step', '${run.avgStrideM!.toStringAsFixed(2)} m'),
          if (run.weatherTempC != null)
            _statCard('Temp', '${run.weatherTempC!.round()}°C'),
          if (run.weatherCode != null)
            _statCard('Weather', _wmoDescription(run.weatherCode!)),
          if (run.weatherWindKph != null)
            _statCard('Wind', '${run.weatherWindKph!.round()} km/h'),
          if (run.weatherPrecipMm != null && run.weatherPrecipMm! > 0)
            _statCard(
              'Precip.',
              '${run.weatherPrecipMm!.toStringAsFixed(1)} mm',
            ),
        ],
      ),
    );
  }

  Widget _mapWidget({bool interactive = true}) {
    final run = _run!;
    final points = run.route.map((p) => LatLng(p.lat, p.lon)).toList();
    final lats = points.map((p) => p.latitude).toList();
    final lons = points.map((p) => p.longitude).toList();
    final bounds = points.isEmpty
        ? null
        : LatLngBounds(
            LatLng(
              lats.reduce((a, b) => a < b ? a : b),
              lons.reduce((a, b) => a < b ? a : b),
            ),
            LatLng(
              lats.reduce((a, b) => a > b ? a : b),
              lons.reduce((a, b) => a > b ? a : b),
            ),
          );
    return points.isEmpty
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (run.treadmill)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Chip(
                      avatar: const Icon(Icons.directions_walk, size: 18),
                      label: const Text('Treadmill'),
                    ),
                  ),
                if (!run.treadmill) const Text('No route data'),
              ],
            ),
          )
        : FlutterMap(
            options: MapOptions(
              initialCameraFit: bounds != null
                  ? CameraFit.bounds(
                      bounds: bounds,
                      padding: const EdgeInsets.all(24),
                    )
                  : null,
              interactionOptions: InteractionOptions(
                flags: interactive ? InteractiveFlag.all : InteractiveFlag.none,
              ),
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'eu.matmoa.mont',
              ),
              PolylineLayer(
                polylines: [
                  Polyline(points: points, strokeWidth: 4, color: Colors.blue),
                ],
              ),
            ],
          );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_error != null || _run == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(_error ?? 'Unknown error')),
      );
    }

    final run = _run!;

    return Scaffold(
      appBar: AppBar(
        title: Text(run.startedAt.toLocal().toString().substring(0, 10)),
        actions: [
          if (run.route.isNotEmpty) ...[
            if (watchBleSupported)
              IconButton(
                icon: const Icon(Icons.send_to_mobile),
                tooltip: 'Send to watch',
                onPressed: () => _sendToWatch(run),
              ),
            IconButton(
              icon: const Icon(Icons.file_download_outlined),
              tooltip: 'Export GPX',
              onPressed: () => _exportGpx(run),
            ),
          ],
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete',
            onPressed: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Delete run?'),
                  content: const Text(
                    'This run will be deleted and won\'t be imported again on future syncs.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: TextButton.styleFrom(foregroundColor: Colors.red),
                      child: const Text('Delete'),
                    ),
                  ],
                ),
              );
              if (confirmed == true) {
                await api.deleteRun(run.id);
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // Wide layout: map on left, scrollable details on right
          if (constraints.maxWidth >= 700) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: constraints.maxWidth * 0.42,
                  child: _mapWidget(interactive: true),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      _statsWrap(run),
                      const Divider(height: 8),
                      if (_hasHr(run)) _hrChart(context, run),
                      if (run.hrSamples.isNotEmpty) _hrOverTimeChart(run),
                      if (run.hrZones != null)
                        HrZonesCard(
                          zones: run.hrZones!,
                          seconds: run.zoneSeconds,
                        ),
                      if (_hasPace(run)) _paceChart(context, run),
                      if (_hasEle(run)) _eleChart(context, run),
                      if (_hasCad(run)) _cadChart(context, run),
                      if (_hasStride(run)) _strideChart(context, run),
                      _lapSplitsTable(context, run),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ],
            );
          }

          // Narrow (phone) layout: all stacked, map is non-interactive
          return ListView(
            children: [
              _statsWrap(run),
              const Divider(height: 8),
              SizedBox(
                height: run.route.isEmpty ? 72 : 240,
                child: _mapWidget(interactive: false),
              ),
              if (_hasHr(run)) _hrChart(context, run),
              if (run.hrSamples.isNotEmpty) _hrOverTimeChart(run),
              if (run.hrZones != null)
                HrZonesCard(zones: run.hrZones!, seconds: run.zoneSeconds),
              if (_hasPace(run)) _paceChart(context, run),
              if (_hasEle(run)) _eleChart(context, run),
              if (_hasCad(run)) _cadChart(context, run),
              if (_hasStride(run)) _strideChart(context, run),
              _lapSplitsTable(context, run),
              const SizedBox(height: 16),
            ],
          );
        },
      ),
    );
  }

  static bool _hasHr(RunDetail run) => run.route.any((p) => p.hr != null);
  static bool _hasPace(RunDetail run) =>
      run.route.length >= 2 && run.route.any((p) => p.t != null);
  static bool _hasEle(RunDetail run) => run.route.any((p) => p.ele != null);
  static bool _hasCad(RunDetail run) => run.route.any((p) => p.cad != null);
  static bool _hasStride(RunDetail run) =>
      run.route.length >= 2 &&
      run.route.any((p) => p.cad != null && p.t != null);

  // Cumulative distance in km for each point in the route
  static List<double> _cumKm(List<RunPoint> pts) {
    final out = <double>[0.0];
    for (int i = 1; i < pts.length; i++) {
      out.add(
        out.last +
            _haversine(pts[i - 1].lat, pts[i - 1].lon, pts[i].lat, pts[i].lon) /
                1000.0,
      );
    }
    return out;
  }

  static String _fmtKm(double km) => '${km.toStringAsFixed(1)} km';

  static String _wmoDescription(int code) {
    switch (code) {
      case 0:
        return 'Clear sky';
      case 1:
        return 'Mainly clear';
      case 2:
        return 'Partly cloudy';
      case 3:
        return 'Overcast';
      case 45:
      case 48:
        return 'Fog';
      case 51:
      case 53:
      case 55:
        return 'Drizzle';
      case 61:
      case 63:
      case 65:
        return 'Rain';
      case 71:
      case 73:
      case 75:
        return 'Snow';
      case 80:
      case 81:
      case 82:
        return 'Rain showers';
      case 85:
      case 86:
        return 'Snow showers';
      case 95:
        return 'Thunderstorm';
      case 96:
      case 99:
        return 'Thunderstorm+hail';
      default:
        return 'code $code';
    }
  }

  Widget _hrChart(BuildContext context, RunDetail run) {
    final pts = run.route.where((p) => p.hr != null).toList();
    final km = _cumKm(pts);
    final spots = List.generate(
      pts.length,
      (i) => FlSpot(km[i], pts[i].hr!.toDouble()),
    );
    return _chartCard(
      title: 'Heart rate (bpm)',
      color: Colors.red,
      spots: _smooth(spots, _smoothing),
      leftLabel: (v) => v.round().toString(),
      bottomLabel: _fmtKm,
    );
  }

  Widget _hrOverTimeChart(RunDetail run) => _chartCard(
    title: 'Heart rate (bpm)',
    color: Colors.red,
    spots: _smooth([
      for (final (t, hr) in run.hrSamples) FlSpot(t / 60, hr.toDouble()),
    ], _smoothing),
    leftLabel: (v) => v.round().toString(),
    bottomLabel: (v) => '${v.round()} min',
  );

  Widget _paceChart(BuildContext context, RunDetail run) {
    final pts = run.route.where((p) => p.t != null).toList();
    if (pts.length < 2) return const SizedBox.shrink();
    final km = _cumKm(pts);

    final List<FlSpot> spots = [];
    const windowSecs = 30;
    for (int i = 0; i < pts.length; i++) {
      int j = i;
      while (j > 0 && (pts[i].t! - pts[j].t!) < windowSecs) {
        j--;
      }
      if (j == i) continue;
      final dt = (pts[i].t! - pts[j].t!).toDouble();
      if (dt <= 0) continue;
      double dm = 0;
      for (int k = j; k < i; k++) {
        dm += _haversine(
          pts[k].lat,
          pts[k].lon,
          pts[k + 1].lat,
          pts[k + 1].lon,
        );
      }
      if (dm < 1) continue;
      final paceMinKm = (dt / dm) * (1000 / 60);
      if (paceMinKm > 20 || paceMinKm < 2) continue;
      spots.add(FlSpot(km[i], paceMinKm));
    }
    if (spots.isEmpty) return const SizedBox.shrink();

    return _chartCard(
      title: 'Pace (min/km)',
      color: Colors.blue,
      spots: _smooth(spots, _smoothing),
      leftLabel: (v) {
        final m = v.floor();
        final s = ((v - m) * 60).round();
        return "$m:${s.toString().padLeft(2, '0')}";
      },
      bottomLabel: _fmtKm,
      flipY: true,
    );
  }

  Widget _eleChart(BuildContext context, RunDetail run) {
    final pts = run.route.where((p) => p.ele != null).toList();
    final km = _cumKm(pts);
    final spots = List.generate(pts.length, (i) => FlSpot(km[i], pts[i].ele!));
    return _chartCard(
      title: 'Elevation (m)',
      color: Colors.green,
      spots: _smooth(spots, _smoothing),
      leftLabel: (v) => v.round().toString(),
      bottomLabel: _fmtKm,
    );
  }

  Widget _cadChart(BuildContext context, RunDetail run) {
    final pts = run.route.where((p) => p.cad != null).toList();
    final km = _cumKm(pts);
    final spots = List.generate(
      pts.length,
      (i) => FlSpot(km[i], pts[i].cad!.toDouble()),
    );
    return _chartCard(
      title: 'Cadence (spm)',
      color: Colors.orange,
      spots: _smooth(spots, _smoothing),
      leftLabel: (v) => v.round().toString(),
      bottomLabel: _fmtKm,
    );
  }

  Widget _strideChart(BuildContext context, RunDetail run) {
    final pts = run.route;
    final allKm = _cumKm(pts);
    final spots = <FlSpot>[];
    for (int i = 1; i < pts.length; i++) {
      final ca = pts[i].cad;
      final ta = pts[i - 1].t;
      final tb = pts[i].t;
      if (ca == null || ca == 0 || ta == null || tb == null) continue;
      final dt = (tb - ta).toDouble();
      if (dt <= 0) continue;
      final dm = _haversine(
        pts[i - 1].lat,
        pts[i - 1].lon,
        pts[i].lat,
        pts[i].lon,
      );
      if (dm < 0.1) continue;
      final stride = (dm / dt) * 60.0 / ca;
      if (stride < 0.25 || stride > 1.75) continue;
      spots.add(FlSpot(allKm[i], stride));
    }
    if (spots.isEmpty) return const SizedBox.shrink();
    return _chartCard(
      title: 'Step length (m)',
      color: Colors.purple,
      spots: _smooth(spots, _smoothing),
      leftLabel: (v) => v.toStringAsFixed(2),
      bottomLabel: _fmtKm,
    );
  }

  static double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dlat = (lat2 - lat1) * math.pi / 180;
    final dlon = (lon2 - lon1) * math.pi / 180;
    final a =
        math.sin(dlat / 2) * math.sin(dlat / 2) +
        math.cos(lat1 * math.pi / 180) *
            math.cos(lat2 * math.pi / 180) *
            math.sin(dlon / 2) *
            math.sin(dlon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  // Simple centred moving average over k points
  static List<FlSpot> _smooth(List<FlSpot> spots, int k) {
    if (k <= 1 || spots.length < k) return spots;
    final half = k ~/ 2;
    final out = <FlSpot>[];
    for (int i = 0; i < spots.length; i++) {
      final lo = math.max(0, i - half);
      final hi = math.min(spots.length - 1, i + half);
      final avg =
          spots.sublist(lo, hi + 1).map((s) => s.y).reduce((a, b) => a + b) /
          (hi - lo + 1);
      out.add(FlSpot(spots[i].x, avg));
    }
    return out;
  }

  Widget _chartCard({
    required String title,
    required Color color,
    required List<FlSpot> spots,
    required String Function(double) leftLabel,
    required String Function(double) bottomLabel,
    bool flipY = false,
  }) {
    final ys = spots.map((s) => s.y).toList();
    final minY = ys.fold(double.infinity, math.min);
    final maxY = ys.fold(double.negativeInfinity, math.max);
    final pad = math.max((maxY - minY) * 0.1, 1.0);
    final xs = spots.map((s) => s.x).toList();
    final maxX = xs.fold(0.0, math.max);
    // Pick a round interval so we get ~5 ticks
    final rawInterval = maxX / 5;
    final interval = rawInterval <= 0.5
        ? 0.5
        : rawInterval <= 1.0
        ? 1.0
        : rawInterval <= 2.0
        ? 2.0
        : rawInterval <= 5.0
        ? 5.0
        : 10.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 8),
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
              SizedBox(
                height: 160,
                child: LineChart(
                  LineChartData(
                    minY: flipY ? minY - pad : minY - pad,
                    maxY: flipY ? maxY + pad : maxY + pad,
                    lineTouchData: LineTouchData(
                      touchTooltipData: LineTouchTooltipData(
                        getTooltipItems: (spots) => spots
                            .map(
                              (s) => LineTooltipItem(
                                leftLabel(s.y),
                                const TextStyle(fontSize: 12),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                    lineBarsData: [
                      LineChartBarData(
                        spots: spots,
                        isCurved: true,
                        color: color,
                        dotData: const FlDotData(show: false),
                        barWidth: 2,
                        belowBarData: BarAreaData(
                          show: true,
                          color: color.withValues(alpha: 0.12),
                        ),
                      ),
                    ],
                    titlesData: FlTitlesData(
                      leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 44,
                          getTitlesWidget: (v, _) => Text(
                            leftLabel(v),
                            style: const TextStyle(fontSize: 9),
                          ),
                        ),
                      ),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 20,
                          interval: interval,
                          getTitlesWidget: (v, _) => Text(
                            bottomLabel(v),
                            style: const TextStyle(fontSize: 9),
                          ),
                        ),
                      ),
                      topTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      rightTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                    ),
                    gridData: const FlGridData(show: true),
                    borderData: FlBorderData(show: false),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _lapSplitsTable(BuildContext context, RunDetail run) {
    // Use raw route points (not FlSpots) for lap split computation
    final pts = run.route;
    final km = _cumKm(pts);
    final splits = computeLapSplits(pts, km);
    if (splits.isEmpty) return const SizedBox.shrink();

    final hasHr = splits.any((s) => s.avgHr != null);
    final hasEle = splits.any((s) => s.elevationDelta != null);
    final hasCad = splits.any((s) => s.avgCadence != null);
    final hasStride = splits.any((s) => s.avgStrideM != null);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Lap splits',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Table(
                columnWidths: const {
                  0: FlexColumnWidth(1),
                  1: FlexColumnWidth(2),
                  2: FlexColumnWidth(2),
                  3: FlexColumnWidth(2),
                  4: FlexColumnWidth(2),
                  5: FlexColumnWidth(2),
                },
                children: [
                  TableRow(
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: Colors.grey.withValues(alpha: 0.3),
                        ),
                      ),
                    ),
                    children: [
                      _th('Km'),
                      _th('Pace'),
                      if (hasHr) _th('HR'),
                      if (hasEle) _th('Elev.'),
                      if (hasCad) _th('Cad.'),
                      if (hasStride) _th('Step'),
                    ],
                  ),
                  ...splits.map(
                    (s) => TableRow(
                      children: [
                        _td('${s.lapNumber}'),
                        _td(
                          s.paceSeconds != null
                              ? '${fmtPaceFromSeconds(s.paceSeconds!)}/km'
                              : '—',
                        ),
                        if (hasHr)
                          _td(
                            s.avgHr != null ? '${s.avgHr!.round()} bpm' : '—',
                          ),
                        if (hasEle)
                          _td(
                            s.elevationDelta != null
                                ? '${s.elevationDelta! >= 0 ? '+' : ''}${s.elevationDelta!.round()} m'
                                : '—',
                          ),
                        if (hasCad)
                          _td(
                            s.avgCadence != null
                                ? '${s.avgCadence!.round()} spm'
                                : '—',
                          ),
                        if (hasStride)
                          _td(
                            s.avgStrideM != null
                                ? '${s.avgStrideM!.toStringAsFixed(2)} m'
                                : '—',
                          ),
                      ],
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

  Widget _th(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        color: Colors.grey,
      ),
    ),
  );

  Widget _td(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(text, style: const TextStyle(fontSize: 12)),
  );
}
