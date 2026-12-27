import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mont/src/hr_zones.dart';
import 'package:mont/src/models.dart';
import 'package:mont/src/views/hr_zones_card.dart';
import 'package:mont/src/views/sleep_section.dart';

SleepNight _night(String date, {int deep = 60, int score = 90}) =>
    SleepNight.fromJson({
      'date': date,
      'start_min': 1410,
      'end_min': 1890,
      'asleep_min': deep + 360,
      'deep_min': deep,
      'light_min': 260,
      'rem_min': 100,
      'awake_min': 10,
      'score': score,
    });

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  testWidgets('shows sleep averages over nights with a gap', (tester) async {
    await _pump(
      tester,
      SleepSection(
        nights: [
          _night('2026-10-24', deep: 60, score: 80),
          _night('2026-10-27', deep: 120, score: 90),
        ],
        onDetails: () {},
      ),
    );
    expect(find.text('7h30'), findsOneWidget);
    expect(find.text('1h30'), findsOneWidget);
    expect(find.text('85'), findsOneWidget);
    expect(find.text('24/10'), findsOneWidget);
    expect(find.text('27/10'), findsOneWidget);
  });

  testWidgets('says when a range has no night', (tester) async {
    await _pump(tester, SleepSection(nights: const [], onDetails: () {}));
    expect(find.text('No sleep data in range'), findsOneWidget);
    expect(find.text('Details'), findsNothing);
  });

  testWidgets('a night in the list has its bedtime and wake time', (
    tester,
  ) async {
    await _pump(tester, SleepNightTile(night: _night('2026-10-24')));
    expect(find.text('23:30–07:30'), findsOneWidget);
  });

  testWidgets('shows the time and limits of each zone', (tester) async {
    await _pump(
      tester,
      const HrZonesCard(
        zones: HrZones(limits: [116, 135, 154, 173], maxHr: 192),
        seconds: [60, 1140, 600, 0, 600],
      ),
    );
    expect(find.text('50% easy'), findsOneWidget);
    expect(find.text('19:00'), findsOneWidget);
    expect(find.text('< 116'), findsOneWidget);
    expect(find.text('116–134'), findsOneWidget);
    expect(find.text('≥ 173'), findsOneWidget);
    expect(find.textContaining('Set yours'), findsOneWidget);
  });
}
