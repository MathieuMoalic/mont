import './api.dart' as api;
import './platform/kv_store.dart' as kv;

class Auth {
  static Future<void> init() async {
    api.setAuthToken(_nonEmpty(await kv.getString(api.kAuthTokenKey)));
    api.setRefreshToken(_nonEmpty(await kv.getString(api.kRefreshTokenKey)));
  }

  static String? _nonEmpty(String? s) => (s == null || s.isEmpty) ? null : s;

  static String? get token => api.authToken;
  static String? get refreshToken => api.refreshToken;

  static Future<void> save(String token, String refreshToken) async {
    api.setAuthToken(token);
    api.setRefreshToken(refreshToken);
    await kv.setString(api.kAuthTokenKey, token);
    await kv.setString(api.kRefreshTokenKey, refreshToken);
  }

  static Future<void> logout() async {
    api.setAuthToken(null);
    api.setRefreshToken(null);
    await kv.setString(api.kAuthTokenKey, '');
    await kv.setString(api.kRefreshTokenKey, '');
  }

  static Future<void> login({required String password}) async {
    final result = await api.login(password: password);
    await save(result.token, result.refreshToken);
  }
}
