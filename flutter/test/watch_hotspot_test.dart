import 'package:flutter_test/flutter_test.dart';
import 'package:mont/src/watch_hotspot.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a hotspot is created once and then reused', () async {
    SharedPreferences.setMockInitialValues({});
    final first = await WatchHotspot.load();
    expect(first.ssid, 'mont-watch');
    expect(first.password, hasLength(12));
    expect(first.joinedBefore, isFalse);

    await first.markJoined();
    final second = await WatchHotspot.load();
    expect(second.ssid, first.ssid);
    expect(second.password, first.password);
    expect(second.joinedBefore, isTrue);
  });

  test('saved details are kept', () async {
    SharedPreferences.setMockInitialValues({
      'watch_hotspot_ssid': 'my watch',
      'watch_hotspot_password': 'password1',
    });
    final hotspot = await WatchHotspot.load();
    expect(hotspot.ssid, 'my watch');
    expect(hotspot.password, 'password1');
  });

  test('a password that is too short is replaced', () async {
    SharedPreferences.setMockInitialValues({
      'watch_hotspot_ssid': 'my watch',
      'watch_hotspot_password': 'short',
    });
    final hotspot = await WatchHotspot.load();
    expect(hotspot.ssid, 'my watch');
    expect(hotspot.password, hasLength(12));
  });
}
