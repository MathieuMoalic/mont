import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mont/src/views/morning_screen.dart';

void main() {
  late DateTime now;
  late List<String?> requested;

  setUp(() {
    now = DateTime(2026, 1, 1, 22);
    requested = [];
  });

  Future<void> run(WidgetTester tester, Future<void> Function() body) =>
      http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(home: MorningScreen(now: () => now)),
          );
          await tester.pump();
          await body();
        },
        () => MockClient((req) async {
          requested.add(req.url.queryParameters['date']);
          return http.Response('', 500);
        }),
      );

  Future<void> sleepUntilMorning(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    now = DateTime(2026, 1, 2, 7);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
  }

  testWidgets('today moves on to the new day', (tester) async {
    await run(tester, () async {
      await sleepUntilMorning(tester);
      expect(requested, ['2026-01-01', '2026-01-02']);
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Friday 02.01.2026'), findsOneWidget);
    });
  });

  testWidgets('a chosen past day stays', (tester) async {
    await run(tester, () async {
      await tester.tap(find.byIcon(Icons.chevron_left));
      await tester.pump();
      await sleepUntilMorning(tester);
      expect(requested.last, '2025-12-31');
    });
  });
}
