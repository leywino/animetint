import 'dart:async';

import 'package:animetint/components/grain_vignette_stack.dart';
import 'package:animetint/controller/exclusion_controller.dart';
import 'package:animetint/controller/overlay_events.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:animetint/controller/tile_controller.dart';
import 'package:animetint/models/filter_limits.dart';
import 'package:animetint/models/filter_preset.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Everything the live preview needs, so it only rebuilds when a filter value
/// actually changes instead of on every provider notification.
typedef _PreviewValues =
    ({
      Color tintColor,
      String? presetName,
      double tintIntensity,
      double noiseIntensity,
      double grainScale,
      bool animateGrain,
      GrainBlendMode blendMode,
      double vignetteIntensity,
    });

enum _MenuAction { addTile, appearance, exclusions, reset }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _isOverlayActive = false;
  bool _isToggling = false;
  StreamSubscription<bool>? _overlayEvents;

  /// Guards against an older [isOverlayActive] reply overwriting a newer event.
  int _statusRequest = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _overlayEvents = OverlayEvents.overlayStateChanges.listen(
      _applyOverlayState,
    );
    unawaited(_initialiseOverlayState());
  }

  /// Reads the real overlay state and restores the filter when the process was
  /// killed while the user had it enabled.
  Future<void> _initialiseOverlayState() async {
    await _fetchOverlayStatus();
    if (!mounted || _isOverlayActive || _isToggling) return;
    try {
      final restored =
          await context.read<SettingsProvider>().restoreOverlayIfEnabled();
      if (restored && mounted) {
        _applyOverlayState(true);
      }
    } on Object catch (error) {
      debugPrint('Overlay restore failed: $error');
    }
  }

  @override
  void dispose() {
    final events = _overlayEvents;
    _overlayEvents = null;
    if (events != null) unawaited(events.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // The tile or another native screen may have changed the overlay state and
    // the filter values while the app was backgrounded.
    unawaited(_refreshSettingsFromStore());
    unawaited(_fetchOverlayStatus());
  }

  Future<void> _refreshSettingsFromStore() async {
    try {
      await context.read<SettingsProvider>().refreshFromStore();
    } on Object catch (error) {
      debugPrint('Settings refresh failed: $error');
    }
  }

  void _applyOverlayState(bool active) {
    // Any in-flight status read was started before this event: discard it.
    _statusRequest++;
    if (!mounted || active == _isOverlayActive) return;
    setState(() => _isOverlayActive = active);
  }

  Future<void> _fetchOverlayStatus() async {
    final request = ++_statusRequest;
    final isActive = await context.read<SettingsProvider>().isOverlayActive();
    if (!mounted || request != _statusRequest) return;
    if (isActive != _isOverlayActive) {
      setState(() => _isOverlayActive = isActive);
    }
  }

  Future<void> _toggleOverlay(bool isEnabled, SettingsProvider provider) async {
    if (_isToggling) return;
    setState(() => _isToggling = true);

    try {
      if (isEnabled) {
        await provider.enableOverlay();
      } else {
        await provider.disableOverlay();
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
      // Best-effort: a missing/busy tile service must not block the toggle.
      unawaited(TileController.requestTileRefresh());
      if (mounted) setState(() => _isToggling = false);
    }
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

  Future<void> _openAppearanceSheet(SettingsProvider settings) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder:
          (sheetContext) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              child: ListenableBuilder(
                listenable: settings,
                builder:
                    (context, _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: Text(
                            'Appearance',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                        ),
                        _themeTile(
                          settings,
                          ThemeSettings.system,
                          Icons.brightness_auto_rounded,
                          'Follow system',
                          'Match the device light or dark theme.',
                        ),
                        _themeTile(
                          settings,
                          ThemeSettings.light,
                          Icons.light_mode_rounded,
                          'Light',
                          'Always use the light theme.',
                        ),
                        _themeTile(
                          settings,
                          ThemeSettings.dark,
                          Icons.dark_mode_rounded,
                          'Dark',
                          'Always use the dark theme.',
                        ),
                      ],
                    ),
              ),
            ),
          ),
    );
  }

  Widget _themeTile(
    SettingsProvider settings,
    ThemeSettings value,
    IconData icon,
    String title,
    String subtitle,
  ) {
    final selected = settings.theme == value;
    return ListTile(
      selected: selected,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing:
          selected
              ? Icon(
                Icons.check_circle_rounded,
                color: Theme.of(context).colorScheme.primary,
              )
              : null,
      onTap: () => settings.theme = value,
    );
  }

  Future<void> _confirmReset(SettingsProvider settings) async {
    final confirmed = await _confirmAction(
      title: 'Reset all settings?',
      message:
          'Tint, grain and animation values will return to their defaults. '
          'Your saved presets are kept.',
      confirmLabel: 'Reset',
    );
    if (!confirmed) return;
    await settings.resetSettings();
    if (mounted) _showPresetMessage('Settings reset to defaults.');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          "AnimeTint",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Tooltip(
              message:
                  _isOverlayActive
                      ? "Turn off screen filter"
                      : "Turn on screen filter",
              child: Switch(
                value: _isOverlayActive,
                onChanged:
                    _isToggling
                        ? null
                        : (value) => _toggleOverlay(
                          value,
                          context.read<SettingsProvider>(),
                        ),
              ),
            ),
          ),
          PopupMenuButton<_MenuAction>(
            tooltip: 'More options',
            onSelected: (action) {
              final settings = context.read<SettingsProvider>();
              switch (action) {
                case _MenuAction.addTile:
                  unawaited(_addTile());
                case _MenuAction.appearance:
                  unawaited(_openAppearanceSheet(settings));
                case _MenuAction.exclusions:
                  unawaited(ExclusionController.openExclusionSettings());
                case _MenuAction.reset:
                  unawaited(_confirmReset(settings));
              }
            },
            itemBuilder:
                (_) => const [
                  PopupMenuItem(
                    value: _MenuAction.addTile,
                    child: _MenuRow(
                      icon: Icons.add_to_home_screen_rounded,
                      label: 'Add Quick Settings tile',
                    ),
                  ),
                  PopupMenuItem(
                    value: _MenuAction.appearance,
                    child: _MenuRow(
                      icon: Icons.palette_outlined,
                      label: 'Appearance',
                    ),
                  ),
                  PopupMenuItem(
                    value: _MenuAction.exclusions,
                    child: _MenuRow(
                      icon: Icons.block_rounded,
                      label: 'App exclusions',
                    ),
                  ),
                  PopupMenuItem(
                    value: _MenuAction.reset,
                    child: _MenuRow(
                      icon: Icons.restore_rounded,
                      label: 'Reset to defaults',
                    ),
                  ),
                ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _buildPreviewSection(),
          const SizedBox(height: 24),
          _buildPresetsSection(),
          const SizedBox(height: 24),
          _buildColorGradingSection(),
          const SizedBox(height: 24),
          _buildVignetteSection(),
          const SizedBox(height: 24),
          _buildFilmGrainSection(),
        ],
      ),
    );
  }

  Widget _buildPreviewSection() {
    return Selector<SettingsProvider, _PreviewValues>(
      selector:
          (_, provider) => (
            tintColor: provider.tintColor,
            presetName: provider.activePreset?.name,
            tintIntensity: provider.tintIntensity,
            noiseIntensity: provider.noiseIntensity,
            grainScale: provider.grainScale,
            animateGrain: provider.animateGrain,
            blendMode: provider.grainBlendMode,
            vignetteIntensity: provider.vignetteIntensity,
          ),
      builder:
          (context, values, _) => RepaintBoundary(
            child: _LivePreview(
              values: values,
              overlayActive: _isOverlayActive,
            ),
          ),
    );
  }

  Widget _buildColorGradingSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader("Color Grading"),
        const SizedBox(height: 8),
        Selector<SettingsProvider, (Color, double)>(
          selector:
              (_, provider) => (provider.tintColor, provider.tintIntensity),
          builder: (context, values, _) {
            final settings = context.read<SettingsProvider>();
            return _buildCard(
              Theme.of(context).colorScheme,
              children: [
                _buildTintColorPicker(settings, values.$1),
                const Divider(height: 28),
                _buildPrecisionSlider(
                  label: "Tint Opacity",
                  value: values.$2,
                  min: FilterLimits.minTintIntensity,
                  max: FilterLimits.maxTintIntensity,
                  displayValue: "${(values.$2 * 100).round()}%",
                  onChanged: (v) => settings.tintIntensity = v,
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildVignetteSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader("Lens Vignette"),
        const SizedBox(height: 8),
        Selector<SettingsProvider, double>(
          selector: (_, provider) => provider.vignetteIntensity,
          builder: (context, value, _) {
            final settings = context.read<SettingsProvider>();
            return _buildCard(
              Theme.of(context).colorScheme,
              children: [
                _buildPrecisionSlider(
                  label: "Edge Darkening",
                  value: value,
                  min: FilterLimits.minVignetteIntensity,
                  max: FilterLimits.maxVignetteIntensity,
                  displayValue:
                      value <= 0.001 ? "Off" : "${(value * 100).round()}%",
                  onChanged: (v) => settings.vignetteIntensity = v,
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    "Darkens the screen corners for a cinematic lens look.",
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildFilmGrainSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader("Film Grain Engine"),
        const SizedBox(height: 8),
        Selector<SettingsProvider, (double, double, bool, GrainBlendMode)>(
          selector:
              (_, provider) => (
                provider.noiseIntensity,
                provider.grainScale,
                provider.animateGrain,
                provider.grainBlendMode,
              ),
          builder: (context, values, _) {
            final settings = context.read<SettingsProvider>();
            return _buildCard(
              Theme.of(context).colorScheme,
              children: [
                _buildPrecisionSlider(
                  label: "Grain Strength",
                  value: values.$1,
                  min: FilterLimits.minNoiseIntensity,
                  max: FilterLimits.maxNoiseIntensity,
                  displayValue: "${(values.$1 * 100).round()}%",
                  onChanged: (v) => settings.noiseIntensity = v,
                ),
                const Divider(height: 24),
                _buildPrecisionSlider(
                  label: "Grain Size",
                  value: values.$2,
                  min: FilterLimits.minGrainScale,
                  max: FilterLimits.maxGrainScale,
                  step: 0.1,
                  displayValue: "${values.$2.toStringAsFixed(1)}x",
                  onChanged: (v) => settings.grainScale = v,
                ),
                const Divider(height: 24),
                _buildBlendModeSelector(settings, values.$4),
                const Divider(height: 24),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    "24fps Film Jitter",
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text("Subtle analog celluloid grain motion"),
                  value: values.$3,
                  onChanged: (v) => settings.animateGrain = v,
                ),
              ],
            );
          },
        ),
      ],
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

  Widget _buildPresetsSection() {
    return Selector<SettingsProvider, (int, String?, int)>(
      selector:
          (_, provider) => (
            provider.presetRevision,
            provider.activePreset?.id,
            provider.presetLoadIssueCount,
          ),
      builder:
          (context, values, _) => _buildPresetsContent(
            context.read<SettingsProvider>(),
            activeId: values.$2,
            hasLoadIssues: values.$3 > 0,
          ),
    );
  }

  Widget _buildPresetsContent(
    SettingsProvider provider, {
    required String? activeId,
    required bool hasLoadIssues,
  }) {
    final activeName = _presetName(provider, activeId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _buildSectionHeader('Presets')),
            _buildActivePresetBadge(activeName),
          ],
        ),
        if (hasLoadIssues) ...[
          const SizedBox(height: 10),
          Card(
            elevation: 0,
            color: Theme.of(
              context,
            ).colorScheme.errorContainer.withValues(alpha: 0.55),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Some saved presets could not be loaded. The remaining '
                      'presets are safe.',
                    ),
                  ),
                  TextButton(
                    onPressed:
                        () => unawaited(provider.clearPresetLoadIssues()),
                    child: const Text('Dismiss'),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text('Built-in presets', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children:
              FilterPreset.builtIns.map((preset) {
                return FilterChip(
                  avatar: _presetColorDot(preset.color),
                  label: Text(preset.name),
                  tooltip: 'Apply the ${preset.name} preset',
                  selected: preset.id == activeId,
                  onSelected: (_) => _applyPreset(provider, preset),
                );
              }).toList(),
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text('My presets', style: Theme.of(context).textTheme.titleSmall),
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
                  final selected = preset.id == activeId;
                  return Card(
                    elevation: 0,
                    color:
                        selected
                            ? Theme.of(context).colorScheme.primaryContainer
                            : Theme.of(context).colorScheme.secondaryContainer
                                .withValues(alpha: 0.55),
                    shape: StadiumBorder(
                      side:
                          selected
                              ? BorderSide(
                                color: Theme.of(context).colorScheme.primary,
                                width: 1.5,
                              )
                              : BorderSide.none,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          selected: selected,
                          button: true,
                          label: 'Apply the ${preset.name} preset',
                          child: TextButton.icon(
                            onPressed: () => _applyPreset(provider, preset),
                            icon:
                                selected
                                    ? const Icon(Icons.check_rounded, size: 18)
                                    : _presetColorDot(preset.color),
                            label: Text(preset.name),
                          ),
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

  Widget _buildActivePresetBadge(String? activeName) {
    final theme = Theme.of(context);
    final isModified = activeName == null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color:
            isModified
                ? theme.colorScheme.surfaceContainerHighest
                : theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isModified ? Icons.tune_rounded : Icons.check_circle_rounded,
            size: 14,
            color:
                isModified
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.onPrimaryContainer,
          ),
          const SizedBox(width: 5),
          Text(
            isModified ? 'Modified' : activeName,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color:
                  isModified
                      ? theme.colorScheme.onSurfaceVariant
                      : theme.colorScheme.onPrimaryContainer,
            ),
          ),
        ],
      ),
    );
  }

  String? _presetName(SettingsProvider provider, String? id) {
    if (id == null) return null;
    for (final preset in FilterPreset.builtIns) {
      if (preset.id == id) return preset.name;
    }
    for (final preset in provider.customPresets) {
      if (preset.id == id) return preset.name;
    }
    return null;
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

  Future<void> _applyPreset(
    SettingsProvider provider,
    FilterPreset preset,
  ) async {
    unawaited(HapticFeedback.selectionClick());
    await provider.applyPreset(preset);
    if (mounted) _showPresetMessage('Applied “${preset.name}”.');
  }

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
      await _applyPreset(provider, preset);
    } else if (action == 'update') {
      if (await _confirmAction(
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
      final index = provider.customPresets.indexWhere(
        (candidate) => candidate.id == preset.id,
      );
      if (await _confirmAction(
        title: 'Delete ${preset.name}?',
        message: 'This custom preset will be removed.',
        confirmLabel: 'Delete',
      )) {
        await provider.deletePreset(preset.id);
        if (mounted) {
          _showPresetMessage(
            'Deleted “${preset.name}”.',
            action: SnackBarAction(
              label: 'Undo',
              onPressed:
                  () => unawaited(_restorePreset(provider, preset, index)),
            ),
          );
        }
      }
    }
  }

  Future<void> _restorePreset(
    SettingsProvider provider,
    FilterPreset preset,
    int index,
  ) async {
    final restored = await provider.restorePreset(
      preset,
      index: index >= 0 ? index : null,
    );
    if (!mounted) return;
    _showPresetMessage(
      restored
          ? 'Restored “${preset.name}”.'
          : 'Could not restore “${preset.name}”.',
    );
  }

  Future<String?> _showPresetNameDialog(
    SettingsProvider provider, {
    required String title,
    String initialName = '',
    String? excludingId,
  }) {
    return showDialog<String>(
      context: context,
      builder:
          (dialogContext) => _PresetNameDialog(
            title: title,
            initialName: initialName,
            validate:
                (value) => provider.isPresetNameAvailable(
                  value,
                  excludingId: excludingId,
                ),
          ),
    );
  }

  Future<bool> _confirmAction({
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

  void _showPresetMessage(String message, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 3),
          action: action,
        ),
      );
  }

  Widget _buildTintColorPicker(SettingsProvider settings, Color tintColor) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text(
        "Tint Color",
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: const Text("Tap to choose or mix a tint color"),
      trailing: Semantics(
        label: 'Current tint color',
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: tintColor,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white24, width: 2),
          ),
        ),
      ),
      onTap: () async {
        Color? picked = await showDialog<Color>(
          context: context,
          builder: (_) => _ColorPickerDialog(initialColor: tintColor),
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
              tooltip: 'Decrease $label',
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
                label: displayValue,
                semanticFormatterCallback: (_) => '$label $displayValue',
                onChanged: onChanged,
              ),
            ),
            IconButton(
              tooltip: 'Increase $label',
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

  Widget _buildBlendModeSelector(
    SettingsProvider settings,
    GrainBlendMode blendMode,
  ) {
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
                tooltip: 'Soft light blend',
                label: Text("Soft", style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: GrainBlendMode.overlay,
                tooltip: 'Overlay contrast blend',
                label: Text("Contrast", style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: GrainBlendMode.multiply,
                tooltip: 'Multiply dark blend',
                label: Text("Dark", style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: GrainBlendMode.screen,
                tooltip: 'Screen light blend',
                label: Text("Light", style: TextStyle(fontSize: 12)),
              ),
            ],
            selected: {blendMode},
            onSelectionChanged: (set) => settings.grainBlendMode = set.first,
          ),
        ),
      ],
    );
  }
}

class _LivePreview extends StatelessWidget {
  final _PreviewValues values;
  final bool overlayActive;

  const _LivePreview({required this.values, required this.overlayActive});

  @override
  Widget build(BuildContext context) {
    // The preview grows with the user's text scale so the labels inside the
    // artwork never clip at 200% accessibility sizes.
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final previewHeight = 160.0 + ((textScale - 1) * 140).clamp(0.0, 240.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: SizedBox(
        height: previewHeight,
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
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        "LIVE FILTER PREVIEW",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.5,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        "${values.presetName ?? 'Custom filter'} • Grain & Color Grade",
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Tint Layer
            Container(
              color: values.tintColor.withValues(alpha: values.tintIntensity),
            ),
            // Grain + Vignette (shader on supported devices, CPU fallback otherwise)
            GrainVignetteStack(
              noiseIntensity: values.noiseIntensity,
              grainScale: values.grainScale,
              animateGrain: values.animateGrain,
              vignetteIntensity: values.vignetteIntensity,
              blendMode: values.blendMode,
            ),
            Positioned(
              top: 10,
              right: 10,
              child: _StatusPill(active: overlayActive),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final bool active;

  const _StatusPill({required this.active});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            active ? Icons.visibility_rounded : Icons.visibility_off_rounded,
            size: 13,
            color: Colors.white,
          ),
          const SizedBox(width: 5),
          Text(
            active ? 'OVERLAY ON' : 'PREVIEW',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
        ],
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MenuRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
      ],
    );
  }
}

/// Owns its [TextEditingController], so the field is never used after the
/// controller was disposed while the dialog route was animating out.
class _PresetNameDialog extends StatefulWidget {
  final String title;
  final String initialName;
  final bool Function(String) validate;

  const _PresetNameDialog({
    required this.title,
    required this.initialName,
    required this.validate,
  });

  @override
  State<_PresetNameDialog> createState() => _PresetNameDialogState();
}

class _PresetNameDialogState extends State<_PresetNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (value.isEmpty) {
      setState(() => _error = 'Enter a name.');
      return;
    }
    if (!widget.validate(value)) {
      setState(() => _error = 'A preset with this name already exists.');
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: FilterLimits.maxPresetNameLength,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(
          labelText: 'Preset name',
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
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
        Expanded(
          child: Slider(
            value: value,
            max: max,
            label: displayValue,
            semanticFormatterCallback: (_) => '$label $displayValue',
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(displayValue, textAlign: TextAlign.end),
        ),
      ],
    );
  }
}
