import 'package:flutter/material.dart';

import '../api.dart' as api;
import '../models.dart';
import '../theme.dart';
import 'exercise_picker_screen.dart';
import 'exercise_history_screen.dart';
import 'set_input_dialog.dart';

class ActiveWorkoutScreen extends StatefulWidget {
  final int workoutId;
  const ActiveWorkoutScreen({super.key, required this.workoutId});

  @override
  State<ActiveWorkoutScreen> createState() => _ActiveWorkoutScreenState();
}

class _ActiveWorkoutScreenState extends State<ActiveWorkoutScreen> {
  WorkoutDetail? _workout;
  String? _error;
  late final Future<Map<int, List<PreviousSet>>> _previousSets;
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _load(scrollToEnd: true);
    _previousSets = _loadPreviousSets();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// Only a help while logging, so the workout stays usable without it.
  Future<Map<int, List<PreviousSet>>> _loadPreviousSets() async {
    final byExercise = <int, List<PreviousSet>>{};
    try {
      for (final set in await api.getPreviousSets(widget.workoutId)) {
        (byExercise[set.exerciseId] ??= []).add(set);
      }
    } catch (e) {
      debugPrint('Loading the previous sets failed: $e');
    }
    return byExercise;
  }

  Future<void> _load({bool scrollToEnd = false}) async {
    try {
      final w = await api.getWorkout(widget.workoutId);
      if (mounted) {
        setState(() {
          _workout = w;
          _error = null;
        });
        if (!scrollToEnd) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollCtrl.hasClients) {
            _scrollCtrl.animateTo(
              _scrollCtrl.position.maxScrollExtent,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _addExercise() async {
    final workout = _workout;
    if (workout == null) return;
    final exercise = await Navigator.push<Exercise>(
      context,
      MaterialPageRoute(
        builder: (_) => ExercisePickerScreen(
          inWorkout: workout.sets.map((s) => s.exerciseId).toSet(),
        ),
      ),
    );
    if (exercise == null || !mounted) return;
    await _addSet(exercise.id, exercise.displayName);
  }

  Future<void> _addSet(int exerciseId, String exerciseName) async {
    final previous = (await _previousSets)[exerciseId];
    if (!mounted) return;
    final setsForExercise = _workout!.sets
        .where((s) => s.exerciseId == exerciseId)
        .toList();
    final setNum = setsForExercise.length + 1;

    int defaultReps = 8;
    double defaultWeight = 0;
    if (setsForExercise.isNotEmpty) {
      final last = setsForExercise.last;
      defaultReps = last.reps;
      defaultWeight = last.weightKg;
    } else if (previous != null) {
      defaultReps = previous.first.reps;
      defaultWeight = previous.first.weightKg;
    }

    final result = await showSetInputDialog(
      context,
      title: exerciseName,
      setNumber: setNum,
      reps: defaultReps,
      weightKg: defaultWeight,
      saveLabel: 'Log Set',
      previous: previous ?? const [],
    );
    if (result == null || !mounted) return;

    try {
      await api.addSet(
        workoutId: widget.workoutId,
        exerciseId: exerciseId,
        setNumber: setNum,
        reps: result.$1,
        weightKg: result.$2,
      );
      _load(scrollToEnd: setsForExercise.isEmpty);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _showExerciseDetails(int exerciseId) async {
    if (!mounted) return;
    try {
      final exercise = await api.listExercises().then(
        (list) => list.firstWhere((e) => e.id == exerciseId),
      );
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ExerciseHistoryScreen(exercise: exercise),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to load exercise details: $e')),
        );
      }
    }
  }

  Future<void> _editSet(WorkoutSet set, int number) async {
    if (!mounted) return;
    final result = await showSetInputDialog(
      context,
      title: 'Edit Set',
      setNumber: number,
      reps: set.reps,
      weightKg: set.weightKg,
      saveLabel: 'Save',
    );
    if (result == null || !mounted) return;

    try {
      await api.updateSet(
        workoutId: widget.workoutId,
        setId: set.id,
        weightKg: result.$2,
        reps: result.$1,
      );
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _deleteSet(WorkoutSet set) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await api.deleteSet(workoutId: widget.workoutId, setId: set.id);
      _load();
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Deleted ${_setDisplay(set.weightKg, set.reps)} '
              'of ${set.exerciseName}',
            ),
            persist: false,
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () => _restoreSet(set, messenger),
            ),
          ),
        );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _restoreSet(
    WorkoutSet set,
    ScaffoldMessengerState messenger,
  ) async {
    try {
      await api.addSet(
        workoutId: widget.workoutId,
        exerciseId: set.exerciseId,
        setNumber: set.setNumber,
        reps: set.reps,
        weightKg: set.weightKg,
        loggedAt: set.loggedAt,
      );
      if (mounted) _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  String _getSessionTitle() {
    if (_workout == null || _workout!.sets.isEmpty) return 'Workout';

    final setCount = _workout!.sets.length;
    final sortedSets = List<WorkoutSet>.from(_workout!.sets)
      ..sort((a, b) => a.loggedAt.compareTo(b.loggedAt));

    if (sortedSets.length >= 2) {
      final duration = sortedSets.last.loggedAt.difference(
        sortedSets.first.loggedAt,
      );
      final hours = duration.inHours;
      final minutes = duration.inMinutes % 60;

      if (hours > 0) {
        return '$setCount sets (${hours}h ${minutes}m)';
      }
      return '$setCount sets (${minutes}m)';
    }

    final mins = sortedSets.first.loggedAt
        .difference(_workout!.startedAt)
        .inMinutes;
    return '$setCount set${setCount > 1 ? "s" : ""} (${mins}m)';
  }

  String _formatDate(DateTime utc) {
    final d = utc.toLocal();
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '${d.day}/${d.month}/${d.year} $h:$m';
  }

  String _setDisplay(double kg, int reps) {
    if (kg == 0) return '$reps reps';
    final weight = kg % 1 == 0 ? '${kg.toInt()}kg' : '${kg}kg';
    return '$weight × $reps reps';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_getSessionTitle())),
      body: Column(children: [Expanded(child: _buildBody())]),
      floatingActionButton: FloatingActionButton(
        onPressed: _workout == null ? null : _addExercise,
        tooltip: 'Add exercise',
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Error: $_error'),
            TextButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }
    if (_workout == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_workout!.sets.isEmpty) {
      return const Center(
        child: Text(
          'No sets logged yet.\nTap + to add an exercise.',
          textAlign: TextAlign.center,
        ),
      );
    }

    // Group sets by exercise, preserving first-seen order
    final Map<int, List<WorkoutSet>> byExercise = {};
    final List<int> order = [];
    for (final s in _workout!.sets) {
      if (!byExercise.containsKey(s.exerciseId)) {
        byExercise[s.exerciseId] = [];
        order.add(s.exerciseId);
      }
      byExercise[s.exerciseId]!.add(s);
    }

    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.only(bottom: 80),
      itemCount: order.length,
      itemBuilder: (ctx, i) {
        final sets = byExercise[order[i]]!;
        final theme = Theme.of(ctx);
        final muscleGroup = sets.first.muscleGroup;
        return Card(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          color: MontColors.getMuscleColor(muscleGroup),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () => _showExerciseDetails(sets.first.exerciseId),
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 0, 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                sets.first.exerciseName,
                                style: theme.textTheme.titleSmall,
                              ),
                            ),
                            if (muscleGroup != null)
                              Text(
                                muscleGroup,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: MontColors.textSecondary.withValues(
                                    alpha: 0.7,
                                  ),
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () =>
                        _addSet(sets.first.exerciseId, sets.first.exerciseName),
                    icon: const Icon(Icons.add),
                    color: theme.colorScheme.primary,
                    tooltip: 'Add set',
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 40,
                    ),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
              ...sets.indexed.map(((int, WorkoutSet) entry) {
                final (i, s) = entry;
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 1,
                  ),
                  child: InkWell(
                    onTap: () => _editSet(s, i + 1),
                    borderRadius: BorderRadius.circular(12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 44,
                          child: Text(
                            'S${i + 1}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            _setDisplay(s.weightKg, s.reps),
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        Text(
                          '${s.loggedAt.toLocal().hour.toString().padLeft(2, '0')}:${s.loggedAt.toLocal().minute.toString().padLeft(2, '0')}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => _deleteSet(s),
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Icon(
                              Icons.close,
                              size: 14,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
              const SizedBox(height: 6),
            ],
          ),
        );
      },
    );
  }
}
