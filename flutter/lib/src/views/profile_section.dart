import 'package:flutter/material.dart';

import '../api.dart' as api;
import '../change_signals.dart';
import '../models.dart';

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
      builder: (_) => _HeightDialog(initial: profile.heightCm),
    );
    if (height != null) await _save((p) => p.copyWith(heightCm: height));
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

class _HeightDialog extends StatefulWidget {
  final int? initial;

  const _HeightDialog({this.initial});

  @override
  State<_HeightDialog> createState() => _HeightDialogState();
}

class _HeightDialogState extends State<_HeightDialog> {
  late String _text = widget.initial?.toString() ?? '';
  String? _error;

  void _submit() {
    final height = int.tryParse(_text.trim());
    if (height == null || height < 50 || height > 250) {
      setState(() => _error = 'Enter a height between 50 and 250 cm');
      return;
    }
    Navigator.pop(context, height);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Height'),
    content: TextFormField(
      initialValue: _text,
      autofocus: true,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(suffixText: 'cm', errorText: _error),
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
