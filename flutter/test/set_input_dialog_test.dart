import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mont/src/models.dart';
import 'package:mont/src/views/set_input_dialog.dart';

void main() {
  late Future<(int, double)?> result;

  Future<void> open(WidgetTester tester, {double weightKg = 20}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => result = showSetInputDialog(
              context,
              title: 'Squat',
              setNumber: 1,
              reps: 8,
              weightKg: weightKg,
              saveLabel: 'Save',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('accepts a comma as decimal separator', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, '22,5');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await result, (8, 22.5));
  });

  testWidgets('keeps quarter kilos when bumping the weight', (tester) async {
    await open(tester, weightKg: 21.25);
    await tester.tap(find.byIcon(Icons.add).first);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await result, (8, 22.25));
  });

  testWidgets('bumping to a round number keeps its zeros', (tester) async {
    await open(tester, weightKg: 99);
    await tester.tap(find.byIcon(Icons.add).first);
    await tester.pump();
    expect(find.text('100'), findsOneWidget);
  });

  testWidgets('stays open on an invalid value', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'abc');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Squat'), findsOneWidget);
    expect(find.textContaining('valid weight'), findsOneWidget);
  });

  test('health log entries are read in local time', () {
    final entry = HealthLogEntry.fromJson({
      'id': 1,
      'kind': 'caffeine',
      'logged_at': '2026-01-15T08:00:00Z',
      'note': null,
      'amount': 80,
      'percent': null,
    });
    expect(entry.loggedAt.isUtc, isFalse);
    expect(entry.loggedAt.toUtc(), DateTime.utc(2026, 1, 15, 8));
    expect(entry.amount, 80.0);
  });
}
