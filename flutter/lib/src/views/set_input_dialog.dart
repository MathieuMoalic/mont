import 'package:flutter/material.dart';

import '../day_math.dart';
import '../models.dart';
import '../theme.dart';
import 'weight_input_dialog.dart';

/// Reps and weight entry for one set. Returns `(reps, weightKg)`, or null when
/// cancelled. Stays open with a hint while a value is not a valid number.
/// [previous] are the sets of the last workout with this exercise.
Future<(int, double)?> showSetInputDialog(
  BuildContext context, {
  required String title,
  required int setNumber,
  required int reps,
  required double weightKg,
  required String saveLabel,
  List<PreviousSet> previous = const [],
}) => showModalBottomSheet<(int, double)>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  backgroundColor: MontColors.surface,
  constraints: const BoxConstraints(maxWidth: 480),
  builder: (_) => SetInputSheet(
    title: title,
    setNumber: setNumber,
    reps: reps,
    weightKg: weightKg,
    saveLabel: saveLabel,
    previous: previous,
  ),
);

class SetInputSheet extends StatefulWidget {
  final String title;
  final int setNumber;
  final int reps;
  final double weightKg;
  final String saveLabel;
  final List<PreviousSet> previous;

  const SetInputSheet({
    super.key,
    required this.title,
    required this.setNumber,
    required this.reps,
    required this.weightKg,
    required this.saveLabel,
    required this.previous,
  });

  @override
  State<SetInputSheet> createState() => _SetInputSheetState();
}

class _SetInputSheetState extends State<SetInputSheet> {
  late final _reps = TextEditingController(text: '${widget.reps}');
  late final _weight = TextEditingController(text: _format(widget.weightKg));
  String? _error;

  @override
  void dispose() {
    _reps.dispose();
    _weight.dispose();
    super.dispose();
  }

  static String _format(double v) {
    final text = v.toStringAsFixed(2);
    return text.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static String _daysAgo(DateTime date) =>
      switch (civilDaysBetween(date.toLocal(), DateTime.now())) {
        <= 0 => 'today',
        1 => 'yesterday',
        final days => '$days days ago',
      };

  void _bump(TextEditingController ctrl, double delta) {
    final value = (parseWeightKg(ctrl.text) ?? 0) + delta;
    ctrl.text = _format(value.clamp(0.0, 9999.0));
    ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
  }

  void _save() {
    final reps = int.tryParse(_reps.text.trim());
    final weight = parseWeightKg(_weight.text);
    if (reps == null || reps < 1 || reps > 9999) {
      setState(() => _error = 'Enter the number of reps');
      return;
    }
    if (weight == null || weight < 0 || weight > 9999) {
      setState(() => _error = 'Enter a valid weight (0 for bodyweight)');
      return;
    }
    Navigator.pop(context, (reps, weight));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: MontColors.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Set ${widget.setNumber}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: MontColors.primary,
                  ),
                ),
              ),
            ],
          ),
          if (widget.previous.isNotEmpty) ...[
            const SizedBox(height: 16),
            _lastTime(theme),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: _counter('Weight (kg)', _weight, decimal: true)),
              const SizedBox(width: 12),
              Expanded(child: _counter('Reps', _reps, decimal: false)),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _save,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              textStyle: theme.textTheme.titleMedium,
            ),
            child: Text(widget.saveLabel),
          ),
        ],
      ),
    );
  }

  Widget _lastTime(ThemeData theme) {
    final faint = theme.textTheme.bodySmall?.copyWith(
      color: MontColors.textSecondary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Last time', style: faint),
            Text(_daysAgo(widget.previous.first.workoutDate), style: faint),
          ],
        ),
        const SizedBox(height: 4),
        for (final (i, set) in widget.previous.indexed)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              // The set to beat now.
              color: i + 1 == widget.setNumber ? MontColors.surfaceLight : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                SizedBox(width: 32, child: Text('${i + 1}', style: faint)),
                Expanded(
                  child: Text(
                    set.weightKg == 0
                        ? 'Bodyweight'
                        : '${_format(set.weightKg)} kg',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                Text('${set.reps} reps', style: theme.textTheme.bodyMedium),
              ],
            ),
          ),
      ],
    );
  }

  Widget _counter(
    String label,
    TextEditingController ctrl, {
    required bool decimal,
  }) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
      decoration: BoxDecoration(
        color: MontColors.surfaceLight,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: MontColors.textSecondary,
            ),
          ),
          Row(
            children: [
              _bumpButton(Icons.remove, 'Less', () => _bump(ctrl, -1)),
              Expanded(
                child: TextField(
                  controller: ctrl,
                  keyboardType: TextInputType.numberWithOptions(
                    decimal: decimal,
                  ),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 8),
                  ),
                ),
              ),
              _bumpButton(Icons.add, 'More', () => _bump(ctrl, 1)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bumpButton(IconData icon, String tooltip, VoidCallback onPressed) =>
      IconButton(
        icon: Icon(icon),
        color: MontColors.primary,
        tooltip: tooltip,
        constraints: const BoxConstraints.tightFor(width: 44, height: 48),
        padding: EdgeInsets.zero,
        onPressed: onPressed,
      );
}
