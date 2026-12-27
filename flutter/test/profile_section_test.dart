import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mont/src/views/profile_section.dart';

void main() {
  testWidgets('shows the profile and saves a new height', (tester) async {
    Map<String, dynamic>? saved;
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: ProfileSection())),
        );
        await tester.pumpAndSettle();
        expect(find.text('1985-12-31'), findsOneWidget);
        expect(find.text('71.5 kg'), findsOneWidget);
        expect(find.text('Not set'), findsWidgets);

        await tester.tap(find.text('Height'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), '18');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(saved, isNull);
        await tester.enterText(find.byType(TextFormField), '183');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.text('183 cm'), findsOneWidget);

        await tester.tap(find.text('Maximum heart rate'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), '195');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.text('195 bpm'), findsOneWidget);

        await tester.tap(find.text('Heart rate zones'));
        await tester.pumpAndSettle();
        await tester.enterText(find.widgetWithText(TextField, '137'), '160');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Each must be higher'), findsOneWidget);
        await tester.enterText(find.widgetWithText(TextField, '160'), '140');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.text('Custom'), findsOneWidget);

        await tester.ensureVisible(find.text('Sex'));
        await tester.tap(find.text('Sex'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Male'));
        await tester.pumpAndSettle();
        expect(find.text('Male'), findsOneWidget);
      },
      () => MockClient((req) async {
        if (req.method == 'PUT') {
          saved = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response('', 204);
        }
        return http.Response(
          '{"birth_date":"1985-12-31","height_cm":null,"sex":null,"weight_kg":71.5}',
          200,
        );
      }),
    );
    expect(saved, {
      'birth_date': '1985-12-31',
      'height_cm': 183,
      'sex': 'male',
      'max_hr': 195,
      'zone_limits': [117, 140, 156, 176],
    });
  });

  testWidgets('an edit during a slow save keeps the first one', (tester) async {
    final server = <String, dynamic>{'height_cm': null, 'sex': null};
    final firstSave = Completer<void>();
    var saves = 0;
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: ProfileSection())),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Height'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), '183');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sex'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Male'));
        await tester.pumpAndSettle();
        expect(saves, 1);
        firstSave.complete();
        await tester.pumpAndSettle();
        expect(find.text('183 cm'), findsOneWidget);
        expect(find.text('Male'), findsOneWidget);
      },
      () => MockClient((req) async {
        if (req.method == 'PUT') {
          if (saves++ == 0) await firstSave.future;
          server.addAll(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response('', 204);
        }
        return http.Response(jsonEncode(server), 200);
      }),
    );
    expect(server, containsPair('height_cm', 183));
    expect(server, containsPair('sex', 'male'));
  });

  testWidgets('a failed save shows what the server has', (tester) async {
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: ProfileSection())),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sex'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Male'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Could not save'), findsOneWidget);
        expect(find.text('Female'), findsOneWidget);
      },
      () => MockClient(
        (req) async => req.method == 'PUT'
            ? http.Response('no', 500)
            : http.Response('{"sex":"female"}', 200),
      ),
    );
  });
}
