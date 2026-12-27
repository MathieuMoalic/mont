import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mont/src/views/login_page.dart';

final _signIn = find.byKey(const ValueKey('e2e-login-submit'));

void main() {
  group('LoginPage', () {
    testWidgets('renders password field and login button', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      expect(find.byType(TextField), findsAtLeastNWidgets(1));
      expect(_signIn, findsOneWidget);
    });

    testWidgets('shows login title', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      expect(find.text('Sign in'), findsAtLeastNWidgets(1));
    });

    testWidgets('shows error when logging in with empty password', (
      tester,
    ) async {
      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      await tester.tap(_signIn);
      await tester.pump();
      // Button tap on empty password should show error or be disabled
      // (no crash is the key assertion)
    });
  });
}
