import 'package:flutter/material.dart';

import '../platform/ble_relay.dart' as ble;

/// Refresh button shown on every tab's app bar. Spins while a watch sync is
/// running (the app-open auto sync or a manual one), otherwise static — and
/// a tap starts a manual sync. [onSynced] fires after the sync completes so
/// the hosting tab can reload its data.
class SyncRefreshButton extends StatelessWidget {
  final VoidCallback? onSynced;

  const SyncRefreshButton({super.key, this.onSynced});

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
      await ble.startManualSync();
      ble.lastSyncCompleted.value = DateTime.now();
      if (context.mounted && onSynced != null) {
        onSynced!();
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
