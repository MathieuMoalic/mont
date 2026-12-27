import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import '../api.dart' as api;
import '../map_tiles.dart';
import '../platform/file_saver.dart' show saveFile;
import '../platform/gpx_picker.dart' show pickGpxFile;
import '../watch_map_install.dart' show WatchMapInstaller;
import '../watch_map_upload.dart';
import 'watch_area_screen.dart';

/// GPX route upload to the watch runs over BLE — Android/iOS only.
bool get watchBleSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

const List<({String value, String label})> _styles = [
  (value: 'cheetah-topo', label: 'CheetahTopo (Amazfit hiking)'),
  (value: 'default', label: 'Default (generic)'),
];

/// Sends a GPX route to the watch, with or without the map tiles around it, or
/// the map tiles of an area.
class WatchMapsScreen extends StatefulWidget {
  const WatchMapsScreen({super.key});

  @override
  State<WatchMapsScreen> createState() => _WatchMapsScreenState();
}

class _WatchMapsScreenState extends State<WatchMapsScreen> {
  final TextEditingController _bufferCtrl = TextEditingController(text: '1.0');
  final TextEditingController _overlapCtrl = TextEditingController(
    text: '0.002',
  );
  final ScrollController _logScroll = ScrollController();
  final WatchMapUpload _upload = WatchMapUpload.instance;

  bool? _serverReady;
  String _style = 'cheetah-topo';
  bool _refreshOsm = false;
  bool _resendAll = false;
  bool _saving = false;
  String? _inputError;

  @override
  void initState() {
    super.initState();
    _upload.addListener(_onUploadChanged);
    _checkReady();
  }

  @override
  void dispose() {
    _upload.removeListener(_onUploadChanged);
    _bufferCtrl.dispose();
    _overlapCtrl.dispose();
    _logScroll.dispose();
    super.dispose();
  }

  void _onUploadChanged() {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_logScroll.hasClients) return;
      _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
    });
  }

  Future<void> _checkReady() async {
    bool ready;
    try {
      ready = await api.mapsReady();
    } catch (_) {
      ready = false;
    }
    if (mounted) setState(() => _serverReady = ready);
  }

  Future<void> _pickGpx() async {
    final picked = await pickGpxFile();
    if (picked == null) return;
    _upload.pick(picked);
    if (mounted) setState(() => _inputError = null);
  }

  Future<void> _pickArea() async {
    final uploaded = _resendAll
        ? <TileXY>{}
        : await WatchMapInstaller.uploadedTiles();
    if (!mounted) return;
    final tiles = await Navigator.of(context).push<Set<TileXY>>(
      MaterialPageRoute(
        builder: (_) => WatchAreaScreen(
          uploaded: uploaded,
          initial: _upload.area ?? const {},
          confirmLabel: WatchMapInstaller.isSupported
              ? 'Upload to watch'
              : 'Build tiles',
        ),
      ),
    );
    if (tiles == null || _upload.busy) return;
    _upload.pickArea(tiles);
    if (!mounted) return;
    await (WatchMapInstaller.isSupported ? _uploadWithTiles() : _buildOnly());
  }

  MapBuildSettings? _settings() {
    final bufferKm = double.tryParse(_bufferCtrl.text.trim());
    final overlapDegrees = double.tryParse(_overlapCtrl.text.trim());
    final valid = bufferKm != null && overlapDegrees != null;
    setState(
      () => _inputError = valid ? null : 'Buffer and overlap must be numbers',
    );
    if (!valid) return null;
    return (style: _style, bufferKm: bufferKm, overlapDegrees: overlapDegrees);
  }

  Future<void> _uploadWithTiles() async {
    final settings = _settings();
    if (settings == null) return;
    final started = _upload.upload(
      settings,
      refreshOsm: _refreshOsm,
      resendAll: _resendAll,
    );
    // A retry continues where the first attempt stopped.
    setState(() {
      _refreshOsm = false;
      _resendAll = false;
    });
    await started;
  }

  Future<void> _buildOnly() async {
    final settings = _settings();
    if (settings != null) {
      await _upload.build(settings, refreshOsm: _refreshOsm);
    }
  }

  Future<void> _saveZip() async {
    setState(() => _saving = true);
    try {
      final bytes = await _upload.zip();
      if (bytes == null) return;
      final saved = await saveFile(
        bytes,
        '11.zip',
        mimeType: 'application/zip',
      );
      if (!mounted || !saved) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Saved 11.zip — unpack it into /mnt/data/map/res/scl/ on the watch',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Saving failed: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _statusCard() {
    final colors = Theme.of(context).colorScheme;
    final error = _inputError ?? _upload.error;
    final (icon, text, background, foreground) = switch (error) {
      final e? => (
        Icons.error_outline,
        e,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      null when _upload.success != null => (
        Icons.check_circle_outline,
        _upload.success!,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      _ => (
        Icons.hourglass_empty,
        _upload.logs.lastOrNull ?? 'Starting…',
        colors.surfaceContainerHighest,
        colors.onSurface,
      ),
    };
    return Card(
      color: background,
      child: ListTile(
        leading: Icon(icon, color: foreground),
        title: Text(text, style: TextStyle(color: foreground)),
      ),
    );
  }

  Widget _logPanel() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      constraints: const BoxConstraints(minHeight: 96, maxHeight: 260),
      child: SingleChildScrollView(
        controller: _logScroll,
        child: Text(
          _upload.logs.isEmpty ? 'Idle.' : _upload.logs.join('\n'),
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _serverReady;
    final gpx = _upload.gpx;
    final area = _upload.area;
    final step = _upload.step;
    final idle = !_upload.busy;
    final canStart = _upload.hasSource && idle;
    Widget spinner() => const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(strokeWidth: 2),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Watch maps')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (ready == null)
            const Center(child: CircularProgressIndicator())
          else ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.route_outlined),
              title: Text(gpx?.name ?? 'No GPX selected'),
              subtitle: const Text('Pick a GPX route to upload'),
              trailing: TextButton(
                onPressed: idle ? _pickGpx : null,
                child: const Text('Pick'),
              ),
            ),
            if (ready)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.grid_on_outlined),
                title: Text(
                  area == null
                      ? 'No area selected'
                      : '${area.length} map '
                            '${area.length == 1 ? 'square' : 'squares'} selected',
                ),
                subtitle: const Text('Or choose an area on the map'),
                trailing: TextButton(
                  onPressed: idle ? _pickArea : null,
                  child: const Text('Choose'),
                ),
              ),
            if (ready == false)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Map tile builds are not available on this server '
                  '(needs MONT_MKGMAP_JAR + java/osmium) — route-only '
                  'upload still works.',
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
            const SizedBox(height: 4),
            if (WatchMapInstaller.isSupported) ...[
              FilledButton.icon(
                onPressed: canStart && ready ? _uploadWithTiles : null,
                icon:
                    step == MapUploadStep.building ||
                        step == MapUploadStep.installing
                    ? spinner()
                    : const Icon(Icons.map_outlined),
                label: Text(switch (step) {
                  MapUploadStep.building => 'Building tiles…',
                  MapUploadStep.installing => 'Uploading to the watch…',
                  _ when area != null => 'Upload map tiles',
                  _ => 'Upload route + map tiles',
                }),
              ),
              const SizedBox(height: 8),
            ],
            if (watchBleSupported) ...[
              FilledButton.tonalIcon(
                onPressed: gpx != null && idle ? _upload.sendRoute : null,
                icon: step == MapUploadStep.sendingRoute
                    ? spinner()
                    : const Icon(Icons.navigation_outlined),
                label: Text(
                  step == MapUploadStep.sendingRoute
                      ? 'Sending route…'
                      : 'Upload route only (no tiles)',
                ),
              ),
              const SizedBox(height: 4),
            ],
            if (!WatchMapInstaller.isSupported && !watchBleSupported)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Route upload needs an Android or iOS device. On the web you '
                  'can still build tiles and download the ZIP (Advanced).',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
            if (_upload.busy ||
                _inputError != null ||
                _upload.error != null ||
                _upload.success != null)
              _statusCard(),
            const SizedBox(height: 8),
            ExpansionTile(
              initiallyExpanded: false,
              childrenPadding: const EdgeInsets.fromLTRB(0, 0, 0, 8),
              title: const Text('Advanced'),
              subtitle: const Text(
                'Tile settings, manual transfer, Wi-Fi, logs',
              ),
              children: [
                DropdownButtonFormField<String>(
                  initialValue: _style,
                  decoration: const InputDecoration(labelText: 'Map style'),
                  items: _styles
                      .map(
                        (s) => DropdownMenuItem(
                          value: s.value,
                          child: Text(s.label),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _style = v);
                  },
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _bufferCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Buffer km',
                          hintText: 'Padding around the route',
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        enabled: idle,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _overlapCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Overlap degrees',
                          hintText: 'Per-tile extraction padding',
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        enabled: idle,
                      ),
                    ),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Refresh OSM cache'),
                  subtitle: const Text(
                    'Re-download Geofabrik data instead of using the cache',
                  ),
                  value: _refreshOsm,
                  onChanged: idle
                      ? (v) => setState(() => _refreshOsm = v ?? false)
                      : null,
                ),
                if (WatchMapInstaller.isSupported)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Upload all tiles again'),
                    subtitle: const Text(
                      'Use this if the map is missing on the watch, '
                      'for example after a factory reset',
                    ),
                    value: _resendAll,
                    onChanged: idle
                        ? (v) => setState(() => _resendAll = v ?? false)
                        : null,
                  ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: canStart && ready ? _buildOnly : null,
                  icon: const Icon(Icons.build_outlined),
                  label: Text(
                    step == MapUploadStep.building
                        ? 'Building…'
                        : 'Generate tiles only',
                  ),
                ),
                if (_upload.hasBuild && idle) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _saving ? null : _saveZip,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('Download 11.zip'),
                  ),
                ],
                const SizedBox(height: 12),
                _logPanel(),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
