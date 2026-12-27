import 'package:flutter/material.dart';

import '../api.dart' as api;
import '../change_signals.dart';
import '../hr_zones.dart';
import '../models.dart';
import 'hr_zones_card.dart';

/// Settings section for the wearer's profile, which the server sends to the
/// watch at every sync.
class ProfileSection extends StatefulWidget {
  const ProfileSection({super.key});

  @override
  State<ProfileSection> createState() => _ProfileSectionState();
}

class _ProfileSectionState extends State<ProfileSection> {
  static const _sexes = {'male': 'Male', 'female': 'Female', 'other': 'Other'};

  WatchProfile? _profile;
  bool _failed = false;
  Future<void> _saving = Future.value();
  int _pendingSaves = 0;

  @override
  void initState() {
    super.initState();
    healthDataVersion.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    healthDataVersion.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final profile = await api.getProfile();
      if (!mounted || _pendingSaves > 0) return;
      setState(() {
        _profile = profile;
        _failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  /// A save sends the whole profile, so an edit builds on the ones before it
  /// and waits for their saves.
  Future<void> _save(WatchProfile Function(WatchProfile) edit) {
    final profile = edit(_profile!);
    setState(() => _profile = profile);
    _pendingSaves++;
    return _saving = _saving.then((_) async {
      String? error;
      try {
        await api.updateProfile(profile);
      } catch (e) {
        error = '$e';
      }
      _pendingSaves--;
      if (error == null || !mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not save: $error')));
      await _load();
    });
  }

  Future<void> _editBirthDate(WatchProfile profile) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: profile.birthDate ?? DateTime(1990),
      firstDate: DateTime(1900),
      lastDate: DateTime.now(),
      initialDatePickerMode: DatePickerMode.year,
      helpText: 'Birth date',
    );
    if (picked != null) await _save((p) => p.copyWith(birthDate: picked));
  }

  Future<void> _editHeight(WatchProfile profile) async {
    final height = await showDialog<int>(
      context: context,
      builder: (_) => _NumberDialog(
        title: 'Height',
        unit: 'cm',
        min: 50,
        max: 250,
        initial: profile.heightCm,
      ),
    );
    if (height != null) await _save((p) => p.copyWith(heightCm: height));
  }

  Future<void> _editMaxHr(WatchProfile profile) async {
    final maxHr = await showDialog<int>(
      context: context,
      builder: (_) => _NumberDialog(
        title: 'Maximum heart rate',
        unit: 'bpm',
        min: 120,
        max: 230,
        initial: profile.maxHr,
      ),
    );
    if (maxHr != null) await _save((p) => p.copyWith(maxHr: maxHr));
  }

  Future<void> _editZones(WatchProfile profile) async {
    final result = await showDialog<({List<int>? limits})>(
      context: context,
      builder: (_) =>
          _ZonesDialog(initial: profile.zoneLimits, maxHr: profile.maxHr),
    );
    if (result != null) await _save((p) => p.withZoneLimits(result.limits));
  }

  Future<void> _editSex(WatchProfile profile) async {
    final sex = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Sex'),
        children: [
          for (final MapEntry(:key, :value) in _sexes.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, key),
              child: Text(value),
            ),
        ],
      ),
    );
    if (sex != null) await _save((p) => p.copyWith(sex: sex));
  }

  Widget _value(String? value) => Text(
    value ?? 'Not set',
    style: value == null
        ? const TextStyle(color: Colors.grey)
        : const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
  );

  List<Widget> _fields(WatchProfile profile) {
    final weight = profile.weightKg;
    final maxHr = profile.maxHr;
    final limits =
        profile.zoneLimits ??
        (maxHr == null ? null : HrZones.defaultLimits(maxHr));
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.cake_outlined),
        title: const Text('Birth date'),
        trailing: _value(profile.birthDateText),
        onTap: () => _editBirthDate(profile),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.height),
        title: const Text('Height'),
        trailing: _value(
          profile.heightCm == null ? null : '${profile.heightCm} cm',
        ),
        onTap: () => _editHeight(profile),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.person_outline),
        title: const Text('Sex'),
        trailing: _value(_sexes[profile.sex]),
        onTap: () => _editSex(profile),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.monitor_weight_outlined),
        title: const Text('Weight'),
        subtitle: const Text('Your latest weigh-in'),
        trailing: _value(
          weight == null ? null : '${weight.toStringAsFixed(1)} kg',
        ),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.favorite_outline),
        title: const Text('Maximum heart rate'),
        subtitle: const Text('For your running zones'),
        trailing: _value(profile.maxHr == null ? null : '${profile.maxHr} bpm'),
        onTap: () => _editMaxHr(profile),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.bar_chart),
        title: const Text('Heart rate zones'),
        subtitle: Text(
          limits == null
              ? 'Shares of your maximum heart rate'
              : [
                  for (final (i, hr) in limits.indexed) 'Z${i + 2} from $hr',
                ].join(' · '),
        ),
        trailing: _value(profile.zoneLimits == null ? 'Default' : 'Custom'),
        onTap: () => _editZones(profile),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Profile',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        const SizedBox(height: 4),
        const Text(
          'Sent to the watch at the next sync',
          style: TextStyle(fontSize: 12, color: Colors.grey),
        ),
        if (profile != null)
          ..._fields(profile)
        else if (_failed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.refresh),
            title: const Text('Could not load the profile'),
            subtitle: const Text('Tap to try again'),
            onTap: _load,
          ),
      ],
    );
  }
}

class _NumberDialog extends StatefulWidget {
  final String title;
  final String unit;
  final int min;
  final int max;
  final int? initial;

  const _NumberDialog({
    required this.title,
    required this.unit,
    required this.min,
    required this.max,
    this.initial,
  });

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late String _text = widget.initial?.toString() ?? '';
  String? _error;

  void _submit() {
    final value = int.tryParse(_text.trim());
    if (value == null || value < widget.min || value > widget.max) {
      setState(
        () => _error = 'Between ${widget.min} and ${widget.max} ${widget.unit}',
      );
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextFormField(
      initialValue: _text,
      autofocus: true,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(suffixText: widget.unit, errorText: _error),
      onChanged: (v) => _text = v,
      onFieldSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Save')),
    ],
  );
}

class _ZonesDialog extends StatefulWidget {
  final List<int>? initial;
  final int? maxHr;

  const _ZonesDialog({this.initial, this.maxHr});

  @override
  State<_ZonesDialog> createState() => _ZonesDialogState();
}

class _ZonesDialogState extends State<_ZonesDialog> {
  late final List<TextEditingController> _fields = [
    for (var i = 0; i < 4; i++) TextEditingController(text: _initial(i)),
  ];
  String? _error;

  String _initial(int i) {
    final maxHr = widget.maxHr;
    final limits =
        widget.initial ?? (maxHr == null ? null : HrZones.defaultLimits(maxHr));
    return limits == null ? '' : '${limits[i]}';
  }

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  void _submit() {
    final limits = [for (final f in _fields) int.tryParse(f.text.trim()) ?? 0];
    final all = [59, ...limits, widget.maxHr ?? 230];
    for (var i = 1; i < all.length; i++) {
      if (all[i] <= all[i - 1]) {
        setState(
          () => _error =
              'Each must be higher than the one before, '
              'from 60 to below ${all.last} bpm',
        );
        return;
      }
    }
    Navigator.pop(context, (limits: limits));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Heart rate zones'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Each zone starts at (bpm)'),
        const SizedBox(height: 12),
        Row(
          spacing: 12,
          children: [
            for (final (i, field) in _fields.indexed)
              Expanded(
                child: Column(
                  children: [
                    HrZoneLabel(zone: i + 1),
                    TextField(
                      controller: field,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      onSubmitted: (_) => _submit(),
                    ),
                  ],
                ),
              ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
    actions: [
      if (widget.initial != null)
        TextButton(
          onPressed: () => Navigator.pop(context, (limits: null)),
          child: const Text('Use defaults'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Save')),
    ],
  );
}
