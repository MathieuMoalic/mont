import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mont/src/auth.dart';
import 'package:mont/src/day_math.dart';
import 'package:mont/src/views/active_workout_screen.dart';
import 'package:mont/src/views/set_input_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Keeps the sets of one workout, like the server does.
class _Server {
  final sets = <Map<String, dynamic>>[];
  bool previousSetsFail = false;
  int _lastId = 0;

  Map<String, dynamic> add(int exercise, int reps, num kg, {String? at}) {
    final set = {
      'id': ++_lastId,
      'exercise_id': exercise,
      'exercise_name': _names[exercise],
      'muscle_group': null,
      'set_number': 7,
      'reps': reps,
      'weight_kg': kg,
      'logged_at':
          at ?? '2026-12-20T10:${_lastId.toString().padLeft(2, '0')}:00Z',
    };
    sets
      ..add(set)
      ..sort(
        (a, b) =>
            (a['logged_at'] as String).compareTo(b['logged_at'] as String),
      );
    return set;
  }

  static const _names = {1: 'Bench Press', 2: 'Pull Up', 3: 'Squat'};

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    if (path.endsWith('/previous-sets')) {
      if (previousSetsFail) return http.Response('', 500);
      return _json([
        for (final (exercise, reps, kg) in [
          (1, 10, 60),
          (1, 7, 62.5),
          (3, 5, 90),
        ])
          {
            'exercise_id': exercise,
            'reps': reps,
            'weight_kg': kg,
            'workout_date': dayOffset(
              DateTime.now(),
              -3,
            ).toUtc().toIso8601String(),
          },
      ]);
    }
    if (path == '/exercises') {
      return _json([
        for (final MapEntry(key: id, value: name) in _names.entries)
          {'id': id, 'name': name},
      ]);
    }
    if (path == '/exercises/categories') {
      return _json({'muscle_groups': [], 'equipment': []});
    }
    if (req.method == 'POST') {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      return _json(
        add(
          body['exercise_id'] as int,
          body['reps'] as int,
          body['weight_kg'] as num,
          at: body['logged_at'] as String?,
        ),
        201,
      );
    }
    if (req.method == 'DELETE') {
      sets.removeWhere((s) => path.endsWith('/sets/${s['id']}'));
      return http.Response('', 204);
    }
    return _json({'id': 5, 'started_at': '2026-12-20T10:00:00Z', 'sets': sets});
  }

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  late _Server server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auth_token': 'token'});
    await Auth.init();
    server = _Server()
      ..add(1, 9, 60)
      ..add(2, 12, 0)
      ..add(1, 8, 65);
  });

  Future<void> run(WidgetTester tester, Future<void> Function() body) =>
      http.runWithClient(() async {
        await tester.pumpWidget(
          const MaterialApp(home: ActiveWorkoutScreen(workoutId: 5)),
        );
        await tester.pumpAndSettle();
        await body();
      }, () => MockClient(server.handle));

  List<String> fields(WidgetTester tester) => [
    for (final f in tester.widgetList<TextField>(
      find.descendant(
        of: find.byType(SetInputSheet),
        matching: find.byType(TextField),
      ),
    ))
      f.controller!.text,
  ];

  testWidgets('a card adds a set filled in from the last one', (tester) async {
    await run(tester, () async {
      expect(find.text('Last time'), findsNothing);
      expect(find.text('S2'), findsOneWidget);
      await tester.tap(find.byTooltip('Add set').first);
      await tester.pumpAndSettle();
      expect(find.text('Set 3'), findsOneWidget);
      expect(find.text('3 days ago'), findsOneWidget);
      expect(find.text('60 kg'), findsOneWidget);
      expect(find.text('10 reps'), findsOneWidget);
      expect(find.text('62.5 kg'), findsOneWidget);
      expect(find.text('7 reps'), findsOneWidget);
      expect(fields(tester), ['65', '8']);
      await tester.tap(find.text('Log Set'));
      await tester.pumpAndSettle();
      expect(find.text('65kg × 8 reps'), findsNWidgets(2));
    });
  });

  testWidgets('a new exercise starts from the first set of last time', (
    tester,
  ) async {
    await run(tester, () async {
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      // Exercises already in the workout come last.
      expect(
        tester.getTopLeft(find.text('Squat')).dy,
        lessThan(tester.getTopLeft(find.text('Bench Press')).dy),
      );
      expect(find.text('In this workout'), findsNWidgets(2));
      await tester.tap(find.text('Squat'));
      await tester.pumpAndSettle();
      expect(find.text('Set 1'), findsOneWidget);
      expect(find.text('90 kg'), findsOneWidget);
      expect(find.text('5 reps'), findsOneWidget);
      expect(fields(tester), ['90', '5']);
    });
  });

  testWidgets('a deleted set can be brought back in place', (tester) async {
    await run(tester, () async {
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      expect(find.text('60kg × 9 reps'), findsNothing);
      expect(find.text('S2'), findsNothing);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('60kg × 9 reps'), findsOneWidget);
      expect(server.sets.first['reps'], 9);
    });
  });

  testWidgets('sets can be logged without the previous ones', (tester) async {
    server.previousSetsFail = true;
    await run(tester, () async {
      await tester.tap(find.byTooltip('Add set').first);
      await tester.pumpAndSettle();
      expect(fields(tester), ['65', '8']);
      expect(find.text('Last time'), findsNothing);
    });
  });
}
