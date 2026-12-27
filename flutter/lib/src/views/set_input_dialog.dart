import 'package:flutter/material.dart';

import 'weight_input_dialog.dart';

/// Reps and weight entry for one set. Returns `(reps, weightKg)`, or null when
/// cancelled. Stays open with a hint while a value is not a valid number.
Future<(int, double)?> showSetInputDialog(
  BuildContext context, {
  required String title,
  required int setNumber,
  required int reps,
  required double weightKg,
  required String saveLabel,
}) => showDialog<(int, double)>(
  context: context,
  builder: (_) => _SetInputDialog(
    title: title,
    setNumber: setNumber,
    reps: reps,
    weightKg: weightKg,
    saveLabel: saveLabel,
  ),
);

class _SetInputDialog extends StatefulWidget {
  final String title;
  final int setNumber;
  final int reps;
  final double weightKg;
  final String saveLabel;

  const _SetInputDialog({
    required this.title,
    required this.setNumber,
    required this.reps,
    required this.weightKg,
    required this.saveLabel,
  });

  @override
  State<_SetInputDialog> createState() => _SetInputDialogState();
}

class _SetInputDialogState extends State<_SetInputDialog> {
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
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Set ${widget.setNumber}',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 16),
          _counterRow('Weight (kg)', _weight, decimal: true),
          const SizedBox(height: 8),
          _counterRow('Reps', _reps, decimal: false),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: Text(widget.saveLabel)),
      ],
    );
  }

  Widget _counterRow(
    String label,
    TextEditingController ctrl, {
    required bool decimal,
  }) => Row(
    children: [
      Expanded(child: Text(label)),
      IconButton(
        icon: const Icon(Icons.remove),
        onPressed: () => _bump(ctrl, -1),
      ),
      SizedBox(
        width: 72,
        child: TextField(
          controller: ctrl,
          keyboardType: TextInputType.numberWithOptions(decimal: decimal),
          textAlign: TextAlign.center,
          decoration: const InputDecoration(isDense: true),
        ),
      ),
      IconButton(icon: const Icon(Icons.add), onPressed: () => _bump(ctrl, 1)),
    ],
  );
}
