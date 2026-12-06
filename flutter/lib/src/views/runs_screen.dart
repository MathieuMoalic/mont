import 'package:flutter/material.dart';

import '../api.dart' as api;
import '../models.dart';
import '../platform/gpx_picker.dart' show pickGpxFile;
import 'run_heatmap_screen.dart';
import 'run_detail_screen.dart';
import 'run_stats_screen.dart';
import 'sync_button.dart';

enum RunSortField { date, distance, duration, pace, avgHr, elevation, calories }

class RunsScreen extends StatefulWidget {
  const RunsScreen({super.key});

  @override
  State<RunsScreen> createState() => _RunsScreenState();
}

class _RunsScreenState extends State<RunsScreen> {
  List<RunSummary> _runs = [];
  List<PersonalRecord> _prs = [];
  bool _loading = true;
  RunSortField _sortField = RunSortField.date;
  bool _sortAscending = false; // false = descending (newest/longest first)

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        api.listRuns(),
        api.getPersonalRecords(),
      ]);
      if (!mounted) return;
      setState(() {
        _runs = results[0] as List<RunSummary>;
        _prs = results[1] as List<PersonalRecord>;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  String _formatDuration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  /// Imports a GPX file — e.g. a workout exported from the Zepp app that the
  /// watch no longer serves from its on-watch history.
  Future<void> _importGpx() async {
    final picked = await pickGpxFile();
    if (picked == null || !mounted) return;
    try {
      final run = await api.importGpx(picked.bytes, picked.name);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported ${(run.distanceM / 1000).toStringAsFixed(2)} km run',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }

  String _formatPace(RunSummary run) {
    if (run.distanceM < 1) return '--';
    final secsPerKm = run.durationS / (run.distanceM / 1000);
    final m = secsPerKm ~/ 60;
    final s = (secsPerKm % 60).round();
    return "$m'${s.toString().padLeft(2, '0')}\"/km";
  }

  Set<int> get _prRunIds => _prs.map((p) => p.runId).toSet();

  double _getPace(RunSummary run) {
    if (run.distanceM < 1) return double.infinity;
    return run.durationS / (run.distanceM / 1000); // seconds per km
  }

  List<RunSummary> get _sortedRuns {
    final sorted = List<RunSummary>.from(_runs);
    sorted.sort((a, b) {
      int cmp;
      switch (_sortField) {
        case RunSortField.date:
          cmp = a.startedAt.compareTo(b.startedAt);
        case RunSortField.distance:
          cmp = a.distanceM.compareTo(b.distanceM);
        case RunSortField.duration:
          cmp = a.durationS.compareTo(b.durationS);
        case RunSortField.pace:
          cmp = _getPace(a).compareTo(_getPace(b));
        case RunSortField.avgHr:
          final aHr = a.avgHr ?? 0;
          final bHr = b.avgHr ?? 0;
          cmp = aHr.compareTo(bHr);
        case RunSortField.elevation:
          final aElev = a.elevationGainM ?? 0;
          final bElev = b.elevationGainM ?? 0;
          cmp = aElev.compareTo(bElev);
        case RunSortField.calories:
          final aCal = a.calories ?? 0;
          final bCal = b.calories ?? 0;
          cmp = aCal.compareTo(bCal);
      }
      return _sortAscending ? cmp : -cmp;
    });
    return sorted;
  }

  String _getSortLabel() {
    final arrow = _sortAscending ? '↑' : '↓';
    switch (_sortField) {
      case RunSortField.date:
        return 'Date $arrow';
      case RunSortField.distance:
        return 'Distance $arrow';
      case RunSortField.duration:
        return 'Duration $arrow';
      case RunSortField.pace:
        return 'Pace $arrow';
      case RunSortField.avgHr:
        return 'Avg HR $arrow';
      case RunSortField.elevation:
        return 'Elevation $arrow';
      case RunSortField.calories:
        return 'Calories $arrow';
    }
  }

  void _showSortMenu() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          initialChildSize: 0.5,
          minChildSize: 0.3,
          maxChildSize: 0.7,
          expand: false,
          builder: (context, scrollController) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Sort by',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: RunSortField.values.map((field) {
                    final isSelected = field == _sortField;
                    String label;
                    switch (field) {
                      case RunSortField.date:
                        label = 'Date';
                      case RunSortField.distance:
                        label = 'Distance';
                      case RunSortField.duration:
                        label = 'Duration';
                      case RunSortField.pace:
                        label = 'Pace';
                      case RunSortField.avgHr:
                        label = 'Avg Heart Rate';
                      case RunSortField.elevation:
                        label = 'Elevation Gain';
                      case RunSortField.calories:
                        label = 'Calories';
                    }
                    return ListTile(
                      leading: Icon(
                        isSelected
                            ? (_sortAscending
                                  ? Icons.arrow_upward
                                  : Icons.arrow_downward)
                            : Icons.sort,
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                      title: Text(label),
                      selected: isSelected,
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          if (_sortField == field) {
                            _sortAscending = !_sortAscending;
                          } else {
                            _sortField = field;
                            // Default directions that make sense
                            _sortAscending =
                                field ==
                                RunSortField.pace; // fastest first for pace
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text('Runs'),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.sort, size: 18),
            label: Text(_getSortLabel(), style: const TextStyle(fontSize: 12)),
            onPressed: _runs.isEmpty ? null : _showSortMenu,
          ),
          IconButton(
            icon: const Icon(Icons.map_outlined),
            tooltip: 'Heatmap',
            onPressed: _runs.isEmpty
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const RunHeatmapScreen()),
                  ),
          ),
          IconButton(
            icon: const Icon(Icons.bar_chart),
            tooltip: 'Stats',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const RunStatsScreen()),
            ),
          ),
          SyncRefreshButton(onSynced: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _runs.isEmpty
          ? const Center(child: Text('No runs yet. Tap ↻ to sync from watch.'))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                itemCount: _sortedRuns.length,
                itemBuilder: (context, i) {
                  final run = _sortedRuns[i];
                  final isPr = _prRunIds.contains(run.id);
                  return ListTile(
                    leading: isPr
                        ? const Icon(Icons.emoji_events, color: Colors.amber)
                        : run.treadmill
                        ? const Icon(Icons.directions_walk)
                        : const Icon(Icons.directions_run),
                    title: Text(
                      '${(run.distanceM / 1000).toStringAsFixed(2)} km  ·  ${_formatDuration(run.durationS)}',
                    ),
                    subtitle: Text(
                      '${run.startedAt.toLocal().toString().substring(0, 16)}  ·  ${_formatPace(run)}${run.treadmill ? '  ·  treadmill' : ''}',
                    ),
                    trailing: Text(
                      run.avgHr != null ? '♥ ${run.avgHr}' : '',
                      style: const TextStyle(color: Colors.red),
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RunDetailScreen(runId: run.id),
                      ),
                    ),
                  );
                },
              ),
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _importGpx,
        icon: const Icon(Icons.upload_file),
        label: const Text('Import GPX'),
      ),
    );
  }
}
