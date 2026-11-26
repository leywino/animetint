import 'dart:convert';
import 'package:animetint/components/film_grain_painter.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:animetint/controller/tile_controller.dart';
import 'package:animetint/models/filter_limits.dart';
import 'package:animetint/models/filter_preset.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _isOverlayActive = false;
  bool _isToggling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _fetchOverlayStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Re-sync when returning to the app: the overlay may have been toggled
    // from the Quick Settings tile or killed while backgrounded.
    if (state == AppLifecycleState.resumed) {
      _fetchOverlayStatus();
    }
  }

  Future<void> _fetchOverlayStatus() async {
    bool isActive = await TileController.isOverlayActive();
    if (mounted) setState(() => _isOverlayActive = isActive);
  }

  Future<void> _toggleOverlay(bool isEnabled, SettingsProvider provider) async {
    if (_isToggling) return;
    setState(() => _isToggling = true);

    try {
      if (isEnabled) {
        await FlutterOverlayWindow.showOverlay(
          height: WindowSize.fullCover,
          width: WindowSize.matchParent,
          flag: OverlayFlag.clickThrough,
          overlayTitle: "AnimeTint",
          overlayContent: "Screen filter active",
          enableDrag: false,
          visibility: NotificationVisibility.visibilityPublic,
        );
        // Push the latest state once the overlay isolate is listening.
        await _pushOverlayState(provider);
      } else {
        await FlutterOverlayWindow.closeOverlay();
      }
    } on Object catch (error) {
      debugPrint('Overlay toggle failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                isEnabled
                    ? "Couldn't start the overlay. Check the display-over-other-apps permission."
                    : "Couldn't stop the overlay. Try again.",
              ),
            ),
          );
      }
    } finally {
      // Reflect the real native state and refresh the Quick Settings tile.
      await _fetchOverlayStatus();
      await TileController.requestTileRefresh();
      if (mounted) setState(() => _isToggling = false);
    }
  }

  /// The overlay isolate needs a moment to register its message listener, so
  /// retry until the channel acknowledges the payload instead of guessing
  /// with a fixed delay.
  Future<void> _pushOverlayState(SettingsProvider provider) async {
    final payload = jsonEncode(provider.toOverlayPayload());
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        final reply = await FlutterOverlayWindow.shareData(payload);
        if (reply != null) return;
      } on PlatformException {
        // Overlay engine is not attached yet.
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }
    debugPrint('Overlay state was not acknowledged by the overlay isolate');
  }

  Future<void> _addTile() async {
    final dispatched = await TileController.requestAddTile();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          dispatched
              ? "Follow the prompt to add the AnimeTint tile."
              : "Add the AnimeTint tile from Quick Settings > Edit tiles.",
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          "AnimeTint",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: "Add Quick Settings tile",
            icon: const Icon(Icons.add_to_home_screen_rounded),
            onPressed: _addTile,
          ),
          IconButton(
            tooltip: "Reset to defaults",
            icon: const Icon(Icons.restore),
            onPressed: () async {
              await settings.resetSettings();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text("Settings reset to default"),
                  duration: Duration(seconds: 1),
                ),
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Tooltip(
              message:
                  _isOverlayActive
                      ? "Turn off screen filter"
                      : "Turn on screen filter",
              child: Switch(
                value: _isOverlayActive,
                onChanged:
                    _isToggling ? null : (val) => _toggleOverlay(val, settings),
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // 1. Live Interactive Preview Card
          _buildLivePreviewCard(settings),
          const SizedBox(height: 20),

          // 2. Curated Presets
          Selector<SettingsProvider, int>(
            selector: (_, provider) => provider.presetRevision,
            builder:
                (context, revision, child) =>
                    _buildPresetsSection(context.read<SettingsProvider>()),
          ),
          const SizedBox(height: 24),

          // 3. Color Grading Controls
          _buildSectionHeader("Color Grading"),
          const SizedBox(height: 8),
          _buildCard(
            colorScheme,
            children: [
              _buildTintColorPicker(settings),
              const Divider(height: 28),
              _buildPrecisionSlider(
                label: "Tint Opacity",
                value: settings.tintIntensity,
                min: FilterLimits.minTintIntensity,
                max: FilterLimits.maxTintIntensity,
                displayValue: "${(settings.tintIntensity * 100).round()}%",
                onChanged: (v) => settings.tintIntensity = v,
              ),
            ],
          ),
          const SizedBox(height: 24),

          // 4. Film Grain & Texture Engine
          _buildSectionHeader("Film Grain Engine"),
          const SizedBox(height: 8),
          _buildCard(
            colorScheme,
            children: [
              _buildPrecisionSlider(
                label: "Grain Strength",
                value: settings.noiseIntensity,
                min: FilterLimits.minNoiseIntensity,
                max: FilterLimits.maxNoiseIntensity,
                displayValue: "${(settings.noiseIntensity * 100).round()}%",
                onChanged: (v) => settings.noiseIntensity = v,
              ),
              const Divider(height: 24),
              _buildPrecisionSlider(
                label: "Grain Size",
                value: settings.grainScale,
                min: FilterLimits.minGrainScale,
                max: FilterLimits.maxGrainScale,
                step: 0.1,
                displayValue: "${settings.grainScale.toStringAsFixed(1)}x",
                onChanged: (v) => settings.grainScale = v,
              ),
              const Divider(height: 24),
              _buildBlendModeSelector(settings),
              const Divider(height: 24),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  "24fps Film Jitter",
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text("Subtle analog celluloid grain motion"),
                value: settings.animateGrain,
                onChanged: (v) => settings.animateGrain = v,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLivePreviewCard(SettingsProvider settings) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: SizedBox(
        height: 150,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Sample gradient backdrop to inspect grain & tint clarity
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xFF1A237E),
                    Color(0xFF880E4F),
                    Color(0xFFFF8F00),
                  ],
                ),
              ),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      "LIVE FILTER PREVIEW",
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.5,
                        fontSize: 12,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      "90s Cel Anime • Grain & Color Grade",
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
            // Tint Layer
            Container(
              color: settings.tintColor.withValues(
                alpha: settings.tintIntensity,
              ),
            ),
            // Grain Layer
            ProceduralFilmGrain(
              intensity: settings.noiseIntensity,
              scale: settings.grainScale,
              animate: settings.animateGrain,
              blendMode: settings.grainBlendMode,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(ColorScheme scheme, {required List<Widget> children}) {
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: children),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Text(
      title.toUpperCase(),
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.bold,
        color: Theme.of(context).colorScheme.primary,
        letterSpacing: 1.2,
      ),
    );
  }

  Widget _buildPresetsSection(SettingsProvider provider) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('Presets'),
        const SizedBox(height: 12),
        Text('Built-in presets', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children:
              FilterPreset.builtIns.map((preset) {
                return ActionChip(
                  avatar: _presetColorDot(preset.color),
                  label: Text(preset.name),
                  onPressed: () async => provider.applyPreset(preset),
                );
              }).toList(),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                'My presets',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            TextButton.icon(
              onPressed: () => _savePreset(provider),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Save current'),
            ),
          ],
        ),
        if (provider.customPresets.isEmpty)
          Card(
            elevation: 0,
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
            child: const Padding(
              padding: EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(Icons.bookmark_add_outlined),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text('Save your current filter to find it here.'),
                  ),
                ],
              ),
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children:
                provider.customPresets.map((preset) {
                  return Card(
                    elevation: 0,
                    color: Theme.of(
                      context,
                    ).colorScheme.secondaryContainer.withValues(alpha: 0.55),
                    shape: const StadiumBorder(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton.icon(
                          onPressed: () async => provider.applyPreset(preset),
                          icon: _presetColorDot(preset.color),
                          label: Text(preset.name),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'Manage ${preset.name}',
                          iconSize: 20,
                          onSelected:
                              (action) =>
                                  _managePreset(provider, preset, action),
                          itemBuilder:
                              (_) => const [
                                PopupMenuItem(
                                  value: 'apply',
                                  child: Text('Apply'),
                                ),
                                PopupMenuItem(
                                  value: 'update',
                                  child: Text('Update from current settings'),
                                ),
                                PopupMenuItem(
                                  value: 'rename',
                                  child: Text('Rename'),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text('Delete'),
                                ),
                              ],
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
                  );
                }).toList(),
          ),
      ],
    );
  }

  Widget _presetColorDot(Color color) => CircleAvatar(
    backgroundColor: color,
    radius: 9,
    child: Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: Colors.black26),
      ),
    ),
  );

  Future<void> _savePreset(SettingsProvider provider) async {
    final name = await _showPresetNameDialog(provider, title: 'Save preset');
    if (name == null) return;
    final preset = await provider.saveCurrentAsPreset(name);
    if (preset != null && mounted) {
      _showPresetMessage('Saved “${preset.name}”.');
    }
  }

  Future<void> _managePreset(
    SettingsProvider provider,
    FilterPreset preset,
    String action,
  ) async {
    if (action == 'apply') {
      await provider.applyPreset(preset);
    } else if (action == 'update') {
      if (await _confirmPresetAction(
        title: 'Update ${preset.name}?',
        message: 'Replace this preset with the current filter settings?',
        confirmLabel: 'Update',
      )) {
        await provider.updatePreset(preset.id);
        if (mounted) _showPresetMessage('Updated “${preset.name}”.');
      }
    } else if (action == 'rename') {
      final name = await _showPresetNameDialog(
        provider,
        title: 'Rename preset',
        initialName: preset.name,
        excludingId: preset.id,
      );
      if (name != null &&
          await provider.renamePreset(preset.id, name) &&
          mounted) {
        _showPresetMessage('Renamed preset to “${name.trim()}”.');
      }
    } else if (action == 'delete') {
      if (await _confirmPresetAction(
        title: 'Delete ${preset.name}?',
        message: 'This custom preset will be removed.',
        confirmLabel: 'Delete',
      )) {
        await provider.deletePreset(preset.id);
        if (mounted) _showPresetMessage('Deleted “${preset.name}”.');
      }
    }
  }

  Future<String?> _showPresetNameDialog(
    SettingsProvider provider, {
    required String title,
    String initialName = '',
    String? excludingId,
  }) async {
    final controller = TextEditingController(text: initialName);
    String? error;
    final result = await showDialog<String>(
      context: context,
      builder:
          (dialogContext) => StatefulBuilder(
            builder: (context, setDialogState) {
              void submit() {
                final value = controller.text.trim();
                if (value.isEmpty) {
                  setDialogState(() => error = 'Enter a name.');
                } else if (!provider.isPresetNameAvailable(
                  value,
                  excludingId: excludingId,
                )) {
                  setDialogState(
                    () => error = 'A preset with this name already exists.',
                  );
                } else {
                  Navigator.pop(dialogContext, value);
                }
              }

              return AlertDialog(
                title: Text(title),
                content: TextField(
                  controller: controller,
                  autofocus: true,
                  maxLength: FilterLimits.maxPresetNameLength,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: 'Preset name',
                    errorText: error,
                  ),
                  onSubmitted: (_) => submit(),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(onPressed: submit, child: const Text('Save')),
                ],
              );
            },
          ),
    );
    controller.dispose();
    return result;
  }

  Future<bool> _confirmPresetAction({
    required String title,
    required String message,
    required String confirmLabel,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder:
            (context) => AlertDialog(
              title: Text(title),
              content: Text(message),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(confirmLabel),
                ),
              ],
            ),
      ) ??
      false;

  void _showPresetMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }

  Widget _buildTintColorPicker(SettingsProvider settings) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text(
        "Tint Color",
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: const Text("Tap to choose or mix a tint color"),
      trailing: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: settings.tintColor,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white24, width: 2),
        ),
      ),
      onTap: () async {
        Color? picked = await showDialog<Color>(
          context: context,
          builder: (_) => _ColorPickerDialog(initialColor: settings.tintColor),
        );
        if (picked != null) settings.tintColor = picked;
      },
    );
  }

  Widget _buildPrecisionSlider({
    required String label,
    required double value,
    required double min,
    required double max,
    double step = 0.01,
    required String displayValue,
    required ValueChanged<double> onChanged,
  }) {
    final clamped = value.clamp(min, max);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                displayValue,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.remove_circle_outline, size: 20),
              onPressed:
                  clamped > min
                      ? () => onChanged((clamped - step).clamp(min, max))
                      : null,
            ),
            Expanded(
              child: Slider(
                value: clamped,
                min: min,
                max: max,
                onChanged: onChanged,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.add_circle_outline, size: 20),
              onPressed:
                  clamped < max
                      ? () => onChanged((clamped + step).clamp(min, max))
                      : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBlendModeSelector(SettingsProvider settings) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          "Grain Blend Style",
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<GrainBlendMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: GrainBlendMode.softLight,
                label: Text("Soft", style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: GrainBlendMode.overlay,
                label: Text("Contrast", style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: GrainBlendMode.multiply,
                label: Text("Dark", style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: GrainBlendMode.screen,
                label: Text("Light", style: TextStyle(fontSize: 12)),
              ),
            ],
            selected: {settings.grainBlendMode},
            onSelectionChanged: (set) => settings.grainBlendMode = set.first,
          ),
        ),
      ],
    );
  }
}

class _ColorPickerDialog extends StatefulWidget {
  final Color initialColor;
  const _ColorPickerDialog({required this.initialColor});

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  static const List<(Color, String)> _swatches = [
    (Color(0xFFFFE082), 'Amber'),
    (Color(0xFFFFB74D), 'Orange'),
    (Color(0xFFFF7043), 'Coral'),
    (Color(0xFFEF5350), 'Red'),
    (Color(0xFFAB47BC), 'Purple'),
    (Color(0xFF42A5F5), 'Blue'),
    (Color(0xFF4DD0E1), 'Cyan'),
    (Color(0xFF66BB6A), 'Green'),
    (Color(0xFFD7CCC8), 'Warm grey'),
    (Color(0xFF121212), 'Charcoal'),
  ];

  late HSVColor _hsv;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.initialColor);
  }

  Color get _color => _hsv.toColor();

  String get _hex {
    final rgb = _color.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  @override
  Widget build(BuildContext context) {
    final selected = _color.toARGB32();
    return AlertDialog(
      title: const Text("Select Tint Color"),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _color,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black26),
                  ),
                ),
                const SizedBox(width: 12),
                Text(_hex, style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 16),
            _buildHsvSlider(
              label: 'Hue',
              value: _hsv.hue,
              max: 360,
              displayValue: '${_hsv.hue.round()}°',
              onChanged: (value) => setState(() => _hsv = _hsv.withHue(value)),
            ),
            _buildHsvSlider(
              label: 'Saturation',
              value: _hsv.saturation,
              max: 1,
              displayValue: '${(_hsv.saturation * 100).round()}%',
              onChanged:
                  (value) => setState(() => _hsv = _hsv.withSaturation(value)),
            ),
            _buildHsvSlider(
              label: 'Brightness',
              value: _hsv.value,
              max: 1,
              displayValue: '${(_hsv.value * 100).round()}%',
              onChanged:
                  (value) => setState(() => _hsv = _hsv.withValue(value)),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final (swatch, label) in _swatches)
                  Semantics(
                    button: true,
                    selected: selected == swatch.toARGB32(),
                    label: label,
                    child: GestureDetector(
                      excludeFromSemantics: true,
                      onTap:
                          () =>
                              setState(() => _hsv = HSVColor.fromColor(swatch)),
                      child: Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: swatch,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color:
                                selected == swatch.toARGB32()
                                    ? Theme.of(context).colorScheme.primary
                                    : Colors.grey.withValues(alpha: 0.4),
                            width: selected == swatch.toARGB32() ? 3.5 : 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text("Cancel"),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _color),
          child: const Text("Apply"),
        ),
      ],
    );
  }

  Widget _buildHsvSlider({
    required String label,
    required double value,
    required double max,
    required String displayValue,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        SizedBox(width: 84, child: Text(label)),
        Expanded(child: Slider(value: value, max: max, onChanged: onChanged)),
        SizedBox(
          width: 44,
          child: Text(displayValue, textAlign: TextAlign.end),
        ),
      ],
    );
  }
}
