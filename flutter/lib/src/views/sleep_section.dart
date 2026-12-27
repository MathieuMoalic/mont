import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';

String _duration(num minutes) {
  final m = minutes.round();
  return '${m ~/ 60}h${(m % 60).toString().padLeft(2, '0')}';
}

/// Hours slept per night by stage, with the watch's score below.
class SleepSection extends StatelessWidget {
  /// Oldest first.
  final List<SleepNight> nights;
  final VoidCallback onDetails;

  const SleepSection({
    super.key,
    required this.nights,
    required this.onDetails,
  });

  static const deepColor = Color(0xFF5B6CF0);
  static const remColor = Color(0xFFD55181);
  static const lightColor = Color(0xFF3987E5);
  static const _axisWidth = 28.0;
  static const _axisStyle = TextStyle(fontSize: 9);
  static const _noTitles = AxisTitles(
    sideTitles: SideTitles(showTitles: false),
  );
  static const _tooltipStyle = TextStyle(fontSize: 11);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Sleep', style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            if (nights.isNotEmpty)
              TextButton(
                onPressed: onDetails,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                ),
                child: const Text('Details'),
              ),
          ],
        ),
        if (nights.isEmpty)
          const SizedBox(
            height: 48,
            child: Center(
              child: Text(
                'No sleep data in range',
                style: TextStyle(fontSize: 12),
              ),
            ),
          )
        else ...[
          _averages(),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (_, box) => _charts(box.maxWidth - _axisWidth),
          ),
        ],
      ],
    ),
  );

  Widget _averages() {
    double average(int Function(SleepNight) value) =>
        nights.map(value).reduce((a, b) => a + b) / nights.length;
    return Row(
      children: [
        _Average('Asleep', _duration(average((n) => n.asleepMin))),
        _Average('Deep', _duration(average((n) => n.deepMin)), deepColor),
        _Average('REM', _duration(average((n) => n.remMin)), remColor),
        _Average('Light', _duration(average((n) => n.lightMin)), lightColor),
        _Average('Score', '${average((n) => n.score).round()}'),
      ],
    );
  }

  Widget _charts(double width) {
    final first = nights.first.date;
    int day(SleepNight n) => n.date.difference(first).inDays;
    final byDay = {for (final n in nights) day(n): n};
    final days = day(nights.last) + 1;
    final barWidth = (width / days * 0.72).clamp(1.5, 14.0);
    final longest = nights.map((n) => n.asleepMin).reduce(math.max) / 60;
    final maxHours = (longest / 2).ceil() * 2.0;
    final lowest = nights.map((n) => n.score).reduce(math.min);
    final minScore = math.min(60, lowest ~/ 20 * 20).toDouble();
    final labelEvery = (days / 5).ceil();

    AxisTitles leftTitles(double interval) => AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        reservedSize: _axisWidth,
        interval: interval,
        getTitlesWidget: (v, _) => Text('${v.toInt()}', style: _axisStyle),
      ),
    );
    FlGridData grid(double interval) => FlGridData(
      drawVerticalLine: false,
      horizontalInterval: interval,
      getDrawingHorizontalLine: (_) =>
          const FlLine(color: MontColors.surfaceLight, strokeWidth: 1),
    );

    BarChartGroupData bar(int x) {
      final night = byDay[x];
      if (night == null) return BarChartGroupData(x: x);
      final deep = night.deepMin / 60;
      final rem = deep + night.remMin / 60;
      final asleep = night.asleepMin / 60;
      return BarChartGroupData(
        x: x,
        barRods: [
          BarChartRodData(
            toY: asleep,
            width: barWidth,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(math.min(3, barWidth / 2)),
            ),
            rodStackItems: [
              BarChartRodStackItem(0, deep, deepColor),
              BarChartRodStackItem(deep, rem, remColor),
              BarChartRodStackItem(rem, asleep, lightColor),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 150,
          child: BarChart(
            BarChartData(
              alignment: BarChartAlignment.spaceAround,
              maxY: maxHours,
              barGroups: [for (var x = 0; x < days; x++) bar(x)],
              gridData: grid(2),
              borderData: FlBorderData(show: false),
              barTouchData: BarTouchData(
                touchTooltipData: BarTouchTooltipData(
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipItem: (group, _, _, _) {
                    final n = byDay[group.x]!;
                    return BarTooltipItem(
                      '${n.dateText}\n${_duration(n.asleepMin)} asleep\n'
                      'deep ${_duration(n.deepMin)}, REM ${_duration(n.remMin)}\n'
                      'score ${n.score}',
                      _tooltipStyle,
                    );
                  },
                ),
              ),
              titlesData: FlTitlesData(
                leftTitles: leftTitles(2),
                topTitles: _noTitles,
                rightTitles: _noTitles,
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 18,
                    getTitlesWidget: (v, _) {
                      final x = v.toInt();
                      if (x % labelEvery != 0) return const SizedBox.shrink();
                      final d = first.add(Duration(days: x));
                      return Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '${d.day}/${d.month}',
                          style: const TextStyle(fontSize: 8),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Score',
          style: TextStyle(fontSize: 11, color: MontColors.textSecondary),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 64,
          child: LineChart(
            LineChartData(
              // Half a day of margin puts each point under its bar.
              minX: -0.5,
              maxX: days - 0.5,
              minY: minScore,
              maxY: 100,
              gridData: grid(20),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                leftTitles: leftTitles(20),
                topTitles: _noTitles,
                rightTitles: _noTitles,
                bottomTitles: _noTitles,
              ),
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipItems: (spots) => [
                    for (final s in spots)
                      LineTooltipItem(
                        '${byDay[s.x.toInt()]!.dateText}: ${s.y.toInt()}',
                        _tooltipStyle,
                      ),
                  ],
                ),
              ),
              lineBarsData: [
                LineChartBarData(
                  spots: [
                    for (final n in nights)
                      FlSpot(day(n).toDouble(), n.score.toDouble()),
                  ],
                  color: MontColors.primary,
                  barWidth: 2,
                  dotData: const FlDotData(show: false),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One night in the details list.
class SleepNightTile extends StatelessWidget {
  final SleepNight night;

  const SleepNightTile({super.key, required this.night});

  static String _clock(int minutes) =>
      '${(minutes ~/ 60 % 24).toString().padLeft(2, '0')}:'
      '${(minutes % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => ListTile(
    dense: true,
    title: Text(night.dateText),
    subtitle: Text('${_clock(night.startMin)}–${_clock(night.endMin)}'),
    trailing: Text(
      '${_duration(night.asleepMin)} • deep ${_duration(night.deepMin)} • '
      'REM ${_duration(night.remMin)} • score ${night.score}',
      style: const TextStyle(fontSize: 12),
    ),
  );
}

class _Average extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _Average(this.label, this.value, [this.color]);

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
        ),
        Row(
          children: [
            if (color != null) ...[
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                color: MontColors.textSecondary,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
