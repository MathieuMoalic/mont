import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';

import '../api.dart' as api;
import '../change_signals.dart';
import '../day_math.dart';
import 'sync_button.dart';
import 'weight_input_dialog.dart';

/// Morning glance: last night's sleep, HRV, the day's heart rate and steps —
/// the stats previously checked in Gadgetbridge every morning.
class MorningScreen extends StatefulWidget {
  final VoidCallback? onWeightSaved;
  final DateTime Function() now;

  const MorningScreen({super.key, this.onWeightSaved, this.now = DateTime.now});

  @override
  State<MorningScreen> createState() => _MorningScreenState();
}

class _MorningScreenState extends State<MorningScreen> {
  /// Today — the backend attributes last night's sleep to the wake-up date and
  /// falls back to the most recent known night while the session hasn't synced
  /// yet, so today's key always shows the latest night plus today's HR/steps.
  late DateTime _date = widget.now();

  /// Whether the screen moves on to the new day after midnight.
  bool _followToday = true;
  late final AppLifecycleListener _lifecycle;
  Map<String, dynamic>? _data;
  double? _latestWeightKg;
  String? _latestWeightAt;
  String? _error;

  static const _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  String get _dateStr {
    final d = _date;
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  bool get _isToday => _dateStr == _fmtDate(widget.now());

  /// "Today", "Yesterday", or the weekday name for older days.
  String get _dayTitle {
    if (_isToday) return 'Today';
    final now = widget.now();
    if (_dateStr == _fmtDate(dayOffset(now, -1))) {
      return 'Yesterday';
    }
    return _weekdays[_date.weekday - 1];
  }

  /// "Monday 19.10.2026"
  String get _fullDate =>
      '${_weekdays[_date.weekday - 1]} '
      '${_date.day.toString().padLeft(2, '0')}.'
      '${_date.month.toString().padLeft(2, '0')}.${_date.year}';

  static String _fmtDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onShow: _load);
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_followToday && !_isToday) {
      setState(() {
        _date = widget.now();
        _data = null;
      });
    }
    final date = _dateStr;
    try {
      final data = await api.getMorning(date);
      if (!mounted || date != _dateStr) return;
      final latest = data['latest_weight'] as Map<String, dynamic>?;
      setState(() {
        _data = data;
        _latestWeightKg = (latest?['weight_kg'] as num?)?.toDouble();
        _latestWeightAt = latest?['measured_at'] as String?;
        _error = null;
      });
    } catch (e) {
      if (!mounted || date != _dateStr) return;
      setState(() => _error = '$e');
    }
  }

  void _shiftDay(int days) {
    if (days > 0 && _isToday) return; // never into the future
    setState(() {
      _date = dayOffset(_date, days);
      _followToday = _isToday;
      _data = null;
    });
    _load();
  }

  /// Weigh-ins can't be back-dated, so the offer only exists on today —
  /// until an entry with today's date exists. `measured_at` is compared in
  /// the app's local-naive convention (see WeightEntry parsing).
  bool get _needsWeighIn {
    if (!_isToday) return false;
    final at = _latestWeightAt;
    if (at == null) return true;
    final parsed = DateTime.parse(at);
    final now = widget.now();
    return parsed.year != now.year ||
        parsed.month != now.month ||
        parsed.day != now.day;
  }

  Future<void> _addWeight() async {
    final entered = await showWeightInputDialog(
      context,
      initialKg: _latestWeightKg,
    );
    if (entered == null || !mounted) return;
    try {
      await api.createWeightEntry(weightKg: entered);
      healthDataVersion.value++; // Health tab reloads its charts
      await _load(); // hides the weigh-in offer
      if (mounted) widget.onWeightSaved?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: Text(_dayTitle),
        actions: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _shiftDay(-1),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: _isToday ? null : () => _shiftDay(1),
          ),
          SyncRefreshButton(onSynced: _load),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await _load();
        },
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Center(
              child: Text(
                _fullDate,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Error: $_error',
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            if (data == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              // Compact single-viewport layout: no Weigh-in title (the button
              // is self-explanatory), sleep window on the headline line, HRV
              // night average inline in its section title, short charts.
              if (_needsWeighIn) ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _addWeight,
                    icon: const Icon(Icons.monitor_weight_outlined),
                    label: const Text('Add weight'),
                  ),
                ),
                const SizedBox(height: 4),
              ],
              _section('Sleep'),
              _sleepCard(data['sleep'] as Map<String, dynamic>?),
              _stepsSection(data),
              _hrvSection(data),
              _hrvCard(data),
              _section('Heart rate'),
              _hrCard(data['hr'] as Map<String, dynamic>?),
            ],
          ],
        ),
      ),
    );
  }

  String _hm(int? ts) {
    if (ts == null) return '--:--';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _dur(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}min' : '${m}min';
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 2),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
    ),
  );

  /// HRV section title with the night average inline (the card itself only
  /// carries the curve — keeps the tab within one viewport).
  Widget _hrvSection(Map<String, dynamic> data) {
    final nightAvg =
        (data['hrv'] as Map<String, dynamic>?)?['night_avg'] as num?;
    return _section(
      nightAvg == null ? 'HRV' : 'HRV · night ${nightAvg.round()} ms',
    );
  }

  /// Steps as an inline section title — the number needs no card of its own.
  Widget _stepsSection(Map<String, dynamic> data) {
    final steps = data['steps'] as num?;
    return _section(steps == null ? 'Steps' : 'Steps · ${steps.round()}');
  }

  Widget _card({required Widget child}) => Card(
    child: Padding(padding: const EdgeInsets.all(10), child: child),
  );

  Widget _stat(String value, String label, {Color? color}) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        value,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(color: color),
      ),
      const SizedBox(height: 2),
      Text(label, style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  // ── sleep ─────────────────────────────────────────────────────────────────

  Widget _sleepCard(Map<String, dynamic>? sleep) {
    final total = (sleep?['total_min'] as num? ?? 0).toInt();
    if (sleep == null || total <= 0) {
      return const Card(child: ListTile(title: Text('No sleep data')));
    }
    final deep = (sleep['deep_min'] as num? ?? 0).toInt();
    final rem = (sleep['rem_min'] as num? ?? 0).toInt();
    final light = (sleep['light_min'] as num? ?? 0).toInt();
    final awake = (sleep['awake_min'] as num? ?? 0).toInt();
    final timeline = (sleep['timeline'] as List? ?? [])
        .map((e) => List.from(e as List))
        .toList();

    return _card(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(_dur(total), style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(width: 8),
              Text(
                '${_hm(sleep['window_start'] as int?)} – ${_hm(sleep['window_end'] as int?)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 6,
            child: timeline.isEmpty
                ? null
                : Row(
                    children: timeline
                        .map(
                          (m) => Expanded(
                            child: Container(
                              color: _stageColor((m[1] as num).toInt()),
                            ),
                          ),
                        )
                        .toList(),
                  ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _stageCol(Colors.indigo.shade700, _dur(deep), 'Deep'),
              _stageCol(Colors.lightBlue, _dur(light), 'Light'),
              _stageCol(Colors.purple, _dur(rem), 'REM'),
              _stageCol(Colors.orange.shade300, _dur(awake), 'Awake'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stageCol(Color color, String value, String label) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(height: 3, width: 60, color: color),
      const SizedBox(height: 4),
      Text(value, style: Theme.of(context).textTheme.bodyMedium),
      Text(label, style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  Color _stageColor(int code) => switch (code) {
    3 => Colors.indigo.shade700, // deep
    2 => Colors.purple, // REM
    1 => Colors.lightBlue, // light
    _ => Colors.orange.shade300, // awake
  };

  // ── shared chart helpers ──────────────────────────────────────────────────

  /// Clock label ("23:00") for an x value in hours relative to the day's
  /// midnight (values may be negative for the previous evening).
  String _clockLabel(double hours) {
    final h = (((hours.round() % 24) + 24) % 24);
    return '${h.toString().padLeft(2, '0')}:00';
  }

  /// Precise clock label ("23:41") for tooltips — keeps minutes.
  String _clockPrecise(double hours) {
    final mins = ((hours * 60).round() % 1440 + 1440) % 1440;
    final h = (mins ~/ 60).toString().padLeft(2, '0');
    final m = (mins % 60).toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Largest whole-hour step that still gives ~5 ticks for `span` hours.
  double _xInterval(double span) {
    for (final step in [1.0, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0]) {
      if (step >= span / 5) return step;
    }
    return 12.0;
  }

  /// Largest round step that still gives ~4 grid lines for `span`.
  double _niceInterval(double span) {
    for (final step in [
      5.0,
      10.0,
      15.0,
      20.0,
      25.0,
      30.0,
      40.0,
      50.0,
      60.0,
      80.0,
      100.0,
    ]) {
      if (step >= span / 4) return step;
    }
    return 100.0;
  }

  Widget _leftLabel(double v, String unit) => Text(
    unit.isEmpty ? v.round().toString() : '${v.round()} $unit',
    style: Theme.of(context).textTheme.bodySmall,
  );

  FlTitlesData _titles({
    required double xInterval,
    required double yInterval,
    required String unit,
    double? hideLabelAtX,
  }) => FlTitlesData(
    show: true,
    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
    bottomTitles: AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        reservedSize: 22,
        interval: xInterval,
        getTitlesWidget: (v, _) {
          // fl_chart adds off-grid min/max edge ticks whose labels collide
          // with the interval ticks or clip at the plot border
          if (!_onGrid(v, xInterval) ||
              (hideLabelAtX != null && v >= hideLabelAtX - xInterval * 0.4)) {
            return const SizedBox.shrink();
          }
          return Text(
            _clockLabel(v),
            style: Theme.of(context).textTheme.bodySmall,
          );
        },
      ),
    ),
    leftTitles: AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        reservedSize: 52,
        interval: yInterval,
        getTitlesWidget: (v, _) => _onGrid(v, yInterval)
            ? _leftLabel(v, unit)
            : const SizedBox.shrink(),
      ),
    ),
  );

  /// Whether a tick value sits on the interval grid (edge ticks don't).
  bool _onGrid(double v, double interval) =>
      ((v / interval).roundToDouble() * interval - v).abs() < 0.01;

  /// Touch feedback for the charts: a tooltip with the precise clock time
  /// and value.
  LineTouchData _touch() => LineTouchData(
    enabled: true,
    touchTooltipData: LineTouchTooltipData(
      getTooltipItems: (spots) => spots
          .map(
            (s) => LineTooltipItem(
              '${_clockPrecise(s.x)} · ${s.y.round()}',
              Theme.of(context).textTheme.bodySmall ?? const TextStyle(),
            ),
          )
          .toList(),
    ),
  );

  // ── HRV and HR ────────────────────────────────────────────────────────────

  Widget _hrvCard(Map<String, dynamic> data) {
    final hrv = data['hrv'] as Map<String, dynamic>?;
    if (hrv == null) return const SizedBox.shrink();
    final spots = _daySpots(hrv['day_points'] ?? hrv['points']);
    final values = spots.map((s) => s.y);
    final empty = values.isEmpty;
    return _dayChartCard(
      spots: spots,
      color: Colors.tealAccent,
      unit: 'ms',
      emptyText: 'No HRV data',
      min: empty ? null : values.reduce(math.min),
      avg: empty ? null : values.reduce((a, b) => a + b) / values.length,
      max: empty ? null : values.reduce(math.max),
    );
  }

  Widget _hrCard(Map<String, dynamic>? hr) {
    if (hr == null) return const SizedBox.shrink();
    return _dayChartCard(
      spots: _daySpots(hr['points']),
      color: Colors.red,
      unit: 'bpm',
      emptyText: 'No HR data',
      min: hr['min'] as num?,
      avg: hr['avg'] as num?,
      max: hr['max'] as num?,
    );
  }

  /// `[seconds since midnight, value]` pairs as chart points in hours.
  List<FlSpot> _daySpots(dynamic points) => [
    for (final p in points as List? ?? const [])
      if ((p[0] as num) >= 0)
        FlSpot((p[0] as num) / 3600.0, (p[1] as num).toDouble()),
  ];

  Widget _dayChartCard({
    required List<FlSpot> spots,
    required Color color,
    required String unit,
    required String emptyText,
    required num? min,
    required num? avg,
    required num? max,
  }) {
    if (spots.isEmpty) return _card(child: Text(emptyText));
    final values = spots.map((s) => s.y);
    final yMin = math.max(
      0.0,
      ((values.reduce(math.min) - 10) / 10).floor() * 10.0,
    );
    final yMax = ((values.reduce(math.max) + 15) / 10).ceil() * 10.0;
    final yInterval = _niceInterval(yMax - yMin);

    // X axis hugs the data: whole-hour bounds around the first/last sample
    // instead of a fixed 0–24 h span that is mostly empty during the day.
    final xMin = spots.first.x.floorToDouble();
    final xMax = math.max(xMin + 1, spots.last.x.ceilToDouble());
    final xInterval = _xInterval(xMax - xMin);

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 108,
            child: LineChart(
              LineChartData(
                minX: xMin,
                maxX: xMax,
                minY: yMin,
                maxY: yMax,
                titlesData: _titles(
                  xInterval: xInterval,
                  yInterval: yInterval,
                  unit: '',
                  hideLabelAtX: xMax,
                ),
                gridData: FlGridData(
                  show: true,
                  verticalInterval: xInterval,
                  horizontalInterval: yInterval,
                  getDrawingHorizontalLine: (v) =>
                      const FlLine(color: Colors.white12, strokeWidth: 1),
                ),
                borderData: FlBorderData(
                  show: true,
                  border: const Border(
                    bottom: BorderSide(color: Colors.white24),
                    left: BorderSide(color: Colors.white24),
                  ),
                ),
                clipData: const FlClipData.all(),
                lineTouchData: _touch(),
                extraLinesData: ExtraLinesData(
                  horizontalLines: [
                    if (avg != null)
                      HorizontalLine(
                        y: avg.toDouble(),
                        color: color.withValues(alpha: 0.7),
                        dashArray: [6, 4],
                        label: HorizontalLineLabel(
                          show: true,
                          labelResolver: (_) => 'avg ${avg.round()}',
                        ),
                      ),
                  ],
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: spots,
                    color: color,
                    dotData: FlDotData(show: spots.length < 3),
                    barWidth: 1.5,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _stat('${min?.round() ?? '--'} $unit', 'Minimum'),
              _stat('${avg?.round() ?? '--'} $unit', 'Average'),
              _stat('${max?.round() ?? '--'} $unit', 'Maximum'),
            ],
          ),
        ],
      ),
    );
  }
}
