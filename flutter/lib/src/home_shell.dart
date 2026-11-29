import 'package:flutter/material.dart';
import 'platform/ble_relay.dart' as ble;
import 'views/calories_screen.dart';
import 'views/health_screen.dart';
import 'views/morning_screen.dart';
import 'views/settings_screen.dart';
import 'views/workouts_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  static const _healthTab = 3;

  static const List<NavigationDestination> _destinations = [
    NavigationDestination(
      icon: Icon(Icons.wb_twilight_outlined, key: ValueKey('e2e-nav-morning')),
      label: 'Morning',
    ),
    NavigationDestination(
      icon: Icon(Icons.fitness_center, key: ValueKey('e2e-nav-workouts')),
      label: 'Workouts',
    ),
    NavigationDestination(
      icon: Icon(Icons.restaurant_outlined, key: ValueKey('e2e-nav-calories')),
      label: 'Calories',
    ),
    NavigationDestination(
      icon: Icon(Icons.monitor_heart_outlined, key: ValueKey('e2e-nav-health')),
      label: 'Health',
    ),
    NavigationDestination(
      icon: Icon(Icons.settings_outlined, key: ValueKey('e2e-nav-settings')),
      label: 'Settings',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    // IndexedStack keeps every tab's state alive (e.g. the Morning tab's
    // selected day) instead of rebuilding from scratch on each switch. The
    // sync banner sits above it so it is visible from every tab.
    return Scaffold(
      key: const ValueKey('e2e-home-screen'),
      body: Column(
        children: [
          const _SyncBanner(),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                MorningScreen(
                  onWeightSaved: () => setState(() => _tab = _healthTab),
                ),
                const WorkoutsScreen(),
                const CaloriesScreen(),
                const HealthScreen(),
                const SettingsScreen(),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        key: const ValueKey('e2e-primary-navigation'),
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: _destinations,
      ),
    );
  }
}

/// Slim banner shown while a watch sync relay session runs: a thin
/// indeterminate progress bar plus the current phase (transport state or the
/// server's fetch progress, e.g. "fetching Hrv (round 2)"). Nulls itself out
/// when idle.
class _SyncBanner extends StatelessWidget {
  const _SyncBanner();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: ble.syncPhase,
      builder: (context, phase, _) {
        if (phase == null || phase.isEmpty) {
          return const SizedBox.shrink();
        }
        final colors = Theme.of(context).colorScheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 18,
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Syncing watch — $phase',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
            ),
            const LinearProgressIndicator(minHeight: 2),
          ],
        );
      },
    );
  }
}
