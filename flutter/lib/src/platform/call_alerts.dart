import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Vibrates the watch while the phone rings, through an Android service that
/// keeps its own Bluetooth connection to the watch. Android only: elsewhere
/// [supported] is false and the calls do nothing.
class CallAlerts {
  static const _channel = MethodChannel('mont/call_alerts');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Whether alerts are on, and the connection state: `off`, `connecting`,
  /// `connected`, `paused`, `wrong_key` or `bluetooth_off`.
  static Future<({bool enabled, String state})> status() async {
    final s = await _channel.invokeMapMethod<String, dynamic>('status');
    return (
      enabled: s?['enabled'] == true,
      state: s?['state'] as String? ?? 'off',
    );
  }

  static Future<void> enable({required String mac, required String authKey}) =>
      _channel.invokeMethod('enable', {'mac': mac, 'auth_key': authKey});

  static Future<void> disable() => _channel.invokeMethod('disable');

  /// Vibrates the watch for a few seconds; false when it is not connected.
  static Future<bool> test() async =>
      await _channel.invokeMethod<bool>('test') ?? false;

  /// Frees the watch for a sync: it serves one connection at a time.
  static Future<void> pause() async {
    if (!supported) return;
    final wasConnected = await _channel.invokeMethod<bool>('pause') ?? false;
    // The watch needs a moment before it accepts the next connection.
    if (wasConnected) await Future<void>.delayed(const Duration(seconds: 2));
  }

  static Future<void> resume() async {
    if (supported) await _channel.invokeMethod<void>('resume');
  }
}
