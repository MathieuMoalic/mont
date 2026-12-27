import 'dart:math';

import 'platform/kv_store.dart' as kv;

const String _ssidKey = 'watch_hotspot_ssid';
const String _passwordKey = 'watch_hotspot_password';
const String _joinedKey = 'watch_hotspot_joined';

/// The name and password the watch is told to use for its Wi-Fi hotspot.
///
/// Android remembers the user's approval by network name, so the name must
/// stay the same between uploads.
class WatchHotspot {
  const WatchHotspot._(this.ssid, this.password, {required this.joinedBefore});

  final String ssid;
  final String password;

  /// Whether this phone has joined the hotspot, so Android no longer asks.
  final bool joinedBefore;

  /// The saved hotspot; whatever is missing is created and saved.
  static Future<WatchHotspot> load() async {
    var ssid = (await kv.getString(_ssidKey) ?? '').trim();
    if (ssid.isEmpty) {
      ssid = 'mont-watch';
      await kv.setString(_ssidKey, ssid);
    }
    var password = await kv.getString(_passwordKey) ?? '';
    // WPA2 needs at least 8 characters.
    if (password.length < 8) {
      password = _randomPassword();
      await kv.setString(_passwordKey, password);
    }
    return WatchHotspot._(
      ssid,
      password,
      joinedBefore: await kv.getString(_joinedKey) == ssid,
    );
  }

  Future<void> markJoined() => kv.setString(_joinedKey, ssid);

  static String _randomPassword() {
    // Without the characters that are easy to mix up when typed by hand.
    const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
    final random = Random.secure();
    return [
      for (var i = 0; i < 12; i++) chars[random.nextInt(chars.length)],
    ].join();
  }
}
