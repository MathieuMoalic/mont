import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mont/src/api.dart' as api;
import 'package:mont/src/auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late int logouts;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'auth_token': 'old',
      'refresh_token': 'refresh',
    });
    await Auth.init();
    logouts = 0;
    api.onAuthFailure = () => logouts++;
  });

  tearDown(() => api.onAuthFailure = null);

  /// Loads the profile from a server whose access token has expired.
  Future<void> load(Future<http.Response> Function() onRefresh) =>
      http.runWithClient(
        () async => await api.getProfile(),
        () => MockClient((req) async {
          if (req.url.path == '/auth/refresh') return onRefresh();
          return req.headers['Authorization'] == 'Bearer new'
              ? http.Response('{}', 200)
              : http.Response('', 401);
        }),
      );

  test('a renewed login retries the request', () async {
    await load(
      () async => http.Response(
        jsonEncode({'token': 'new', 'refresh_token': 'refresh2'}),
        200,
      ),
    );
    expect(logouts, 0);
    expect(Auth.token, 'new');
    expect(Auth.refreshToken, 'refresh2');
  });

  test('a rejected login logs out', () async {
    await expectLater(
      load(() async => http.Response('', 401)),
      throwsA(isA<api.SessionExpiredException>()),
    );
    expect(logouts, 1);
  });

  for (final (name, answer) in <(String, Future<http.Response> Function())>[
    ('a lost connection', () async => throw http.ClientException('offline')),
    ('a server error', () async => http.Response('', 502)),
    ('too many requests', () async => http.Response('', 429)),
  ]) {
    test('$name keeps the login', () async {
      await expectLater(load(answer), throwsException);
      expect(logouts, 0);
      expect(Auth.refreshToken, 'refresh');
    });
  }
}
