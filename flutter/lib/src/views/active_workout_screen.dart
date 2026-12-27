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
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final w = await api.getWorkout(widget.workoutId);
      if (mounted) {
        setState(() {
          _workout = w;
          _error = null;
        });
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

  Future<void> _addSet() async {
    final exercise = await Navigator.push<Exercise>(
      context,
      MaterialPageRoute(builder: (_) => const ExercisePickerScreen()),
    );
    if (exercise == null || !mounted) return;

    final setsForExercise = _workout!.sets
        .where((s) => s.exerciseId == exercise.id)
        .toList();
    final setNum = setsForExercise.length + 1;

    // Pre-fill with last logged values for this exercise
    int defaultReps = 8;
    double defaultWeight = 0;
    if (setsForExercise.isNotEmpty) {
      final last = setsForExercise.last;
      defaultReps = last.reps;
      defaultWeight = last.weightKg;
    } else {
      try {
        final history = await api.getExerciseHistory(exercise.id);
        if (history.isNotEmpty) {
          final last = history.last;
          defaultReps = last.repsAtMax;
          defaultWeight = last.maxWeightKg;
        }
      } catch (_) {}
    }
    if (!mounted) return;

    final result = await showSetInputDialog(
      context,
      title: exercise.name,
      setNumber: setNum,
      reps: defaultReps,
      weightKg: defaultWeight,
      saveLabel: 'Log Set',
    );
    if (result == null || !mounted) return;

    try {
      await api.addSet(
        workoutId: widget.workoutId,
        exerciseId: exercise.id,
        setNumber: setNum,
        reps: result.$1,
        weightKg: result.$2,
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

  Future<void> _editSet(WorkoutSet set) async {
    if (!mounted) return;
    final result = await showSetInputDialog(
      context,
      title: 'Edit Set',
      setNumber: set.setNumber,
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

  Future<void> _deleteSet(int setId) async {
    try {
      await api.deleteSet(workoutId: widget.workoutId, setId: setId);
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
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
        onPressed: _addSet,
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
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                child: InkWell(
                  onTap: () => _showExerciseDetails(sets.first.exerciseId),
                  borderRadius: BorderRadius.circular(12),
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
              ...sets.map(
                (s) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 1,
                  ),
                  child: InkWell(
                    onTap: () => _editSet(s),
                    borderRadius: BorderRadius.circular(12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 44,
                          child: Text(
                            'S${s.setNumber}',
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
                          onTap: () => _deleteSet(s.id),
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
                ),
              ),
              const SizedBox(height: 6),
            ],
          ),
        );
      },
    );
  }
}
