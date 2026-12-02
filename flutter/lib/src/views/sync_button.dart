import 'package:flutter/material.dart';

import '../platform/ble_relay.dart' as ble;

/// Refresh button shown on every tab's app bar. Spins while a watch sync is
/// running (the app-open auto sync or a manual one), otherwise static — and
/// a tap starts a manual sync. [onSynced] fires whenever any sync completes
/// (auto or manual, from any tab) so the hosting screen reloads its data.
class SyncRefreshButton extends StatefulWidget {
  final VoidCallback? onSynced;

  const SyncRefreshButton({super.key, this.onSynced});

  @override
  State<SyncRefreshButton> createState() => _SyncRefreshButtonState();
}

class _SyncRefreshButtonState extends State<SyncRefreshButton> {
  @override
  void initState() {
    super.initState();
    ble.lastSyncCompleted.addListener(_handleSyncCompleted);
  }

  @override
  void dispose() {
    ble.lastSyncCompleted.removeListener(_handleSyncCompleted);
    super.dispose();
  }

  void _handleSyncCompleted() {
    if (!mounted) return;
    widget.onSynced?.call();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: ble.syncPhase,
      builder: (context, phase, _) {
        final busy = phase != null && phase.isNotEmpty;
        return IconButton(
          tooltip: busy ? 'Syncing watch…' : 'Sync watch',
          onPressed: busy ? null : () => _startSync(context),
          icon: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh),
        );
      },
    );
  }

  Future<void> _startSync(BuildContext context) async {
    try {
      final outcome = await ble.startManualSync();
      if (!context.mounted) return;
      if (outcome.startsWith('fail') || outcome.startsWith('degraded')) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Sync: $outcome')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Sync failed: $e')));
      }
    }
  }
}
