import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../api.dart' as api;
import '../platform/ble_relay.dart' as ble;
import '../platform/call_alerts.dart';
import '../platform/kv_store.dart' as kv;

/// Settings switch for vibrating the watch on phone calls.
class CallAlertsTile extends StatefulWidget {
  const CallAlertsTile({super.key});

  @override
  State<CallAlertsTile> createState() => _CallAlertsTileState();
}

class _CallAlertsTileState extends State<CallAlertsTile> {
  bool _enabled = false;
  bool _busy = false;
  String _state = 'off';
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final status = await CallAlerts.status();
    if (!mounted) return;
    setState(() {
      _enabled = status.enabled;
      _state = status.state;
    });
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggle(bool on) async {
    setState(() => _busy = true);
    try {
      on ? await _enable() : await CallAlerts.disable();
    } catch (e) {
      _show('Could not change call alerts: $e');
    } finally {
      await _refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enable() async {
    final granted = await [
      Permission.phone,
      Permission.contacts,
      Permission.notification,
      Permission.bluetoothConnect,
    ].request();
    if (granted[Permission.phone]?.isGranted != true ||
        granted[Permission.bluetoothConnect]?.isGranted != true) {
      _show('Call alerts need the phone and nearby devices permissions');
      return;
    }
    final config = await api.getCompanionConfig();
    final mac = config.mac ?? await kv.getString(ble.kWatchMacKey);
    if (mac == null || mac.isEmpty) {
      _show('Sync the watch once first, so the app knows which one it is');
      return;
    }
    await CallAlerts.enable(mac: mac, authKey: config.authKey);
  }

  Future<void> _test() async {
    if (!await CallAlerts.test()) _show('The watch is not connected yet');
  }

  String get _subtitle => switch (_state) {
    _ when !_enabled => 'Vibrate the watch and show who is calling',
    'connected' => 'Watch connected',
    'paused' => 'Paused while the watch syncs',
    'wrong_key' => 'The watch rejected the auth key set on the server',
    'bluetooth_off' => 'Bluetooth is off',
    _ => 'Waiting for the watch…',
  };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
    valueListenable: ble.syncPhase,
    builder: (context, phase, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.phone_in_talk_outlined),
          title: const Text('Phone calls on the watch'),
          subtitle: Text(_subtitle),
          value: _enabled,
          onChanged: _busy || phase != null ? null : _toggle,
        ),
        if (_enabled)
          TextButton.icon(
            onPressed: _state == 'connected' ? _test : null,
            icon: const Icon(Icons.vibration),
            label: const Text('Test on the watch'),
          ),
      ],
    ),
  );
}
