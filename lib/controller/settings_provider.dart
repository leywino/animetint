import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:animetint/controller/overlay_gateway.dart';
import 'package:animetint/models/filter_limits.dart';
import 'package:animetint/models/filter_preset.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ThemeSettings {
  system,
  light,
  dark;

  ThemeMode get themeMode => switch (this) {
    ThemeSettings.system => ThemeMode.system,
    ThemeSettings.light => ThemeMode.light,
    ThemeSettings.dark => ThemeMode.dark,
  };
}

/// Persisted preference keys, defined once so the getters, setters, overlay
/// payload and reset path can never drift apart.
abstract final class _PrefsKeys {
  static const tintColor = 'tint_color';
  static const tintIntensity = 'tint_intensity';
  static const noiseIntensity = 'noise_intensity';
  static const grainScale = 'grain_scale';
  static const animateGrain = 'animate_grain';
  static const grainBlend = 'grain_blend';
  static const vignetteIntensity = 'vignette_intensity';
  static const theme = 'theme';
  static const excludedApps = 'excluded_apps';
}

class SettingsProvider with ChangeNotifier {
  static const customPresetsKey = 'custom_presets';

  /// Version of the persisted preset document. Older installs stored a bare
  /// JSON list; [loadCustomPresets] still reads that legacy shape.
  static const presetStorageVersion = 1;

  static const _defaultTintColor = 0xFFFFB74D;
  static const _defaultTintIntensity = 0.15;
  static const _defaultNoiseIntensity = 0.08;
  static const _defaultGrainScale = 1.0;
  static const _defaultVignetteIntensity = 0.0;

  /// Rapid slider changes are coalesced into one overlay update.
  static const _overlaySyncDelay = Duration(milliseconds: 80);

  final SharedPreferences prefs;
  final OverlayGateway _overlayGateway;
  List<FilterPreset> _customPresets = [];
  int _presetRevision = 0;
  int _presetLoadIssueCount = 0;
  Timer? _overlaySyncTimer;

  SettingsProvider(
    this.prefs, {
    OverlayGateway? overlayGateway,
    bool loadPresets = true,
  }) : _overlayGateway = overlayGateway ?? const FlutterOverlayGateway() {
    if (loadPresets) loadCustomPresets();
  }

  List<FilterPreset> get customPresets => List.unmodifiable(_customPresets);

  /// Bumped whenever the custom preset list changes.
  ///
  /// Lets the presets UI depend on preset edits only, instead of rebuilding on
  /// every tint/grain slider tick.
  int get presetRevision => _presetRevision;

  /// Number of saved presets that could not be decoded during the last load.
  int get presetLoadIssueCount => _presetLoadIssueCount;

  /// Loads valid records independently so a damaged record does not discard
  /// other saved presets. Supports both the legacy bare-list format and the
  /// versioned document written by [_persistCustomPresets].
  void loadCustomPresets() {
    final stored = prefs.getString(customPresetsKey);
    if (stored == null) return;
    _presetLoadIssueCount = 0;
    try {
      final decoded = jsonDecode(stored);
      final items = _decodePresetList(decoded);
      if (items == null) {
        log('Unable to read saved presets: unexpected document shape');
        return;
      }

      final loaded = <FilterPreset>[];
      final ids = <String>{};
      final names = <String>{
        for (final preset in FilterPreset.builtIns) preset.name.toLowerCase(),
      };
      for (final item in items) {
        if (item is! Map) {
          _presetLoadIssueCount++;
          continue;
        }
        try {
          final preset = FilterPreset.fromJson(Map<String, dynamic>.from(item));
          if (preset.isBuiltIn) {
            _presetLoadIssueCount++;
            continue;
          }
          if (!ids.add(preset.id) || !names.add(preset.name.toLowerCase())) {
            _presetLoadIssueCount++;
            continue;
          }
          loaded.add(preset);
        } on Object {
          // Skip only the invalid record.
          _presetLoadIssueCount++;
        }
      }
      _customPresets = loaded;
      _presetRevision++;
    } on Object catch (error) {
      log('Unable to read saved presets: $error');
      _customPresets = [];
    }
  }

  /// Dismisses the load warning and rewrites storage without the bad records.
  Future<void> clearPresetLoadIssues() async {
    if (_presetLoadIssueCount == 0) return;
    _presetLoadIssueCount = 0;
    notifyListeners();
    await _persistCustomPresets();
  }

  List<Object?>? _decodePresetList(Object? decoded) {
    if (decoded is List) return decoded; // Legacy (unversioned) format.
    if (decoded is Map) {
      final presets = decoded['presets'];
      if (presets is List) return presets;
    }
    return null;
  }

  bool isPresetNameAvailable(String name, {String? excludingId}) {
    final normalized = name.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (FilterPreset.builtIns.any(
      (preset) => preset.name.toLowerCase() == normalized,
    )) {
      return false;
    }
    return !_customPresets.any(
      (preset) =>
          preset.id != excludingId && preset.name.toLowerCase() == normalized,
    );
  }

  Future<FilterPreset?> saveCurrentAsPreset(String name) async {
    final trimmedName = name.trim();
    if (!isPresetNameAvailable(trimmedName)) return null;

    final timestamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    var id = 'custom-$timestamp';
    var suffix = 1;
    while (_customPresets.any((preset) => preset.id == id)) {
      id = 'custom-$timestamp-${suffix++}';
    }

    final preset = _capturePreset(id, trimmedName);
    _customPresets = [..._customPresets, preset];
    _presetRevision++;
    await _persistCustomPresets();
    notifyListeners();
    return preset;
  }

  Future<void> applyPreset(FilterPreset preset) async {
    await Future.wait([
      prefs.setInt(_PrefsKeys.tintColor, preset.tintColor),
      prefs.setDouble(_PrefsKeys.tintIntensity, preset.tintIntensity),
      prefs.setDouble(_PrefsKeys.noiseIntensity, preset.noiseIntensity),
      prefs.setDouble(_PrefsKeys.grainScale, preset.grainScale),
      prefs.setBool(_PrefsKeys.animateGrain, preset.animateGrain),
      prefs.setInt(_PrefsKeys.grainBlend, preset.grainBlendMode),
      prefs.setDouble(_PrefsKeys.vignetteIntensity, preset.vignetteIntensity),
    ]);
    _overlaySyncTimer?.cancel();
    notifyListeners();
    await _pushToOverlay();
  }

  Future<bool> updatePreset(String id) async {
    final index = _customPresets.indexWhere((preset) => preset.id == id);
    if (index < 0) return false;
    final existing = _customPresets[index];
    _customPresets[index] = _capturePreset(existing.id, existing.name);
    _presetRevision++;
    await _persistCustomPresets();
    notifyListeners();
    return true;
  }

  Future<bool> renamePreset(String id, String newName) async {
    final index = _customPresets.indexWhere((preset) => preset.id == id);
    final trimmedName = newName.trim();
    if (index < 0 || !isPresetNameAvailable(trimmedName, excludingId: id)) {
      return false;
    }
    _customPresets[index] = _customPresets[index].copyWith(name: trimmedName);
    _presetRevision++;
    await _persistCustomPresets();
    notifyListeners();
    return true;
  }

  Future<bool> deletePreset(String id) async {
    final index = _customPresets.indexWhere((preset) => preset.id == id);
    if (index < 0) return false;
    _customPresets.removeAt(index);
    _presetRevision++;
    await _persistCustomPresets();
    notifyListeners();
    return true;
  }

  /// Re-inserts a deleted preset, used by the delete-undo action.
  Future<bool> restorePreset(FilterPreset preset, {int? index}) async {
    if (preset.isBuiltIn ||
        _customPresets.any((candidate) => candidate.id == preset.id) ||
        !isPresetNameAvailable(preset.name, excludingId: preset.id)) {
      return false;
    }
    final insertion =
        index == null
            ? _customPresets.length
            : (index < 0
                ? 0
                : (index > _customPresets.length
                    ? _customPresets.length
                    : index));
    _customPresets = [
      ..._customPresets.take(insertion),
      preset,
      ..._customPresets.skip(insertion),
    ];
    _presetRevision++;
    await _persistCustomPresets();
    notifyListeners();
    return true;
  }

  /// Whether the current filter values are exactly this preset.
  bool matchesPreset(FilterPreset preset) =>
      preset.tintColor == tintColor.toARGB32() &&
      preset.tintIntensity == tintIntensity &&
      preset.noiseIntensity == noiseIntensity &&
      preset.grainScale == grainScale &&
      preset.animateGrain == animateGrain &&
      preset.grainBlendMode == grainBlendMode.index &&
      preset.vignetteIntensity == vignetteIntensity;

  /// The preset matching the current settings, if any.
  FilterPreset? get activePreset {
    for (final preset in FilterPreset.builtIns) {
      if (matchesPreset(preset)) return preset;
    }
    for (final preset in _customPresets) {
      if (matchesPreset(preset)) return preset;
    }
    return null;
  }

  FilterPreset _capturePreset(String id, String name) => FilterPreset(
    id: id,
    name: name,
    tintColor: tintColor.toARGB32(),
    tintIntensity: tintIntensity,
    noiseIntensity: noiseIntensity,
    grainScale: grainScale,
    animateGrain: animateGrain,
    grainBlendMode: grainBlendMode.index,
    vignetteIntensity: vignetteIntensity,
  );

  Future<void> _persistCustomPresets() async {
    final json = jsonEncode({
      'version': presetStorageVersion,
      'presets': _customPresets.map((preset) => preset.toJson()).toList(),
    });
    await prefs.setString(customPresetsKey, json);
  }

  // Tint Settings
  Color get tintColor =>
      Color(prefs.getInt(_PrefsKeys.tintColor) ?? _defaultTintColor);

  set tintColor(Color color) {
    unawaited(prefs.setInt(_PrefsKeys.tintColor, color.toARGB32()));
    _scheduleOverlaySync();
  }

  double get tintIntensity => _clamped(
    prefs.getDouble(_PrefsKeys.tintIntensity) ?? _defaultTintIntensity,
    FilterLimits.minTintIntensity,
    FilterLimits.maxTintIntensity,
  );

  set tintIntensity(double value) {
    unawaited(
      prefs.setDouble(
        _PrefsKeys.tintIntensity,
        _clamped(
          value,
          FilterLimits.minTintIntensity,
          FilterLimits.maxTintIntensity,
        ),
      ),
    );
    _scheduleOverlaySync();
  }

  // Advanced Noise / Film Grain Settings
  double get noiseIntensity => _clamped(
    prefs.getDouble(_PrefsKeys.noiseIntensity) ?? _defaultNoiseIntensity,
    FilterLimits.minNoiseIntensity,
    FilterLimits.maxNoiseIntensity,
  );

  set noiseIntensity(double value) {
    unawaited(
      prefs.setDouble(
        _PrefsKeys.noiseIntensity,
        _clamped(
          value,
          FilterLimits.minNoiseIntensity,
          FilterLimits.maxNoiseIntensity,
        ),
      ),
    );
    _scheduleOverlaySync();
  }

  double get grainScale => _clamped(
    prefs.getDouble(_PrefsKeys.grainScale) ?? _defaultGrainScale,
    FilterLimits.minGrainScale,
    FilterLimits.maxGrainScale,
  );

  set grainScale(double value) {
    unawaited(
      prefs.setDouble(
        _PrefsKeys.grainScale,
        _clamped(value, FilterLimits.minGrainScale, FilterLimits.maxGrainScale),
      ),
    );
    _scheduleOverlaySync();
  }

  bool get animateGrain => prefs.getBool(_PrefsKeys.animateGrain) ?? false;

  set animateGrain(bool value) {
    unawaited(prefs.setBool(_PrefsKeys.animateGrain, value));
    _scheduleOverlaySync();
  }

  GrainBlendMode get grainBlendMode => _enumAt(
    GrainBlendMode.values,
    prefs.getInt(_PrefsKeys.grainBlend),
    GrainBlendMode.softLight,
  );

  set grainBlendMode(GrainBlendMode mode) {
    unawaited(prefs.setInt(_PrefsKeys.grainBlend, mode.index));
    _scheduleOverlaySync();
  }

  // Vignette Settings
  double get vignetteIntensity => _clamped(
    prefs.getDouble(_PrefsKeys.vignetteIntensity) ?? _defaultVignetteIntensity,
    FilterLimits.minVignetteIntensity,
    FilterLimits.maxVignetteIntensity,
  );

  set vignetteIntensity(double value) {
    unawaited(
      prefs.setDouble(
        _PrefsKeys.vignetteIntensity,
        _clamped(
          value,
          FilterLimits.minVignetteIntensity,
          FilterLimits.maxVignetteIntensity,
        ),
      ),
    );
    _scheduleOverlaySync();
  }

  // Excluded Apps
  Set<String> get excludedApps => (prefs.getStringList(_PrefsKeys.excludedApps) ?? <String>[]).toSet();

  Future<void> setExcludedApps(Set<String> packages) async {
    await prefs.setStringList(_PrefsKeys.excludedApps, packages.toList());
    notifyListeners();
  }

  Future<void> addExcludedApp(String packageName) async {
    final current = excludedApps;
    if (!current.contains(packageName)) {
      await setExcludedApps({...current, packageName});
    }
  }

  Future<void> removeExcludedApp(String packageName) async {
    final current = excludedApps;
    if (current.contains(packageName)) {
      await setExcludedApps(current.where((p) => p != packageName).toSet());
    }
  }

  ThemeSettings get theme => _enumAt(
    ThemeSettings.values,
    prefs.getInt(_PrefsKeys.theme),
    ThemeSettings.system,
  );

  set theme(ThemeSettings t) {
    unawaited(prefs.setInt(_PrefsKeys.theme, t.index));
    notifyListeners();
  }

  Map<String, dynamic> toOverlayPayload() => {
    'tintColor': tintColor.toARGB32(),
    'tintIntensity': tintIntensity,
    'noiseIntensity': noiseIntensity,
    'grainScale': grainScale,
    'animateGrain': animateGrain,
    'grainBlend': grainBlendMode.index,
    'vignetteIntensity': vignetteIntensity,
  };

  void applyFromPayload(Map<String, dynamic> data) {
    final color = data['tintColor'];
    if (color is int) {
      unawaited(prefs.setInt(_PrefsKeys.tintColor, color));
    }

    final tint = data['tintIntensity'];
    if (tint is num && tint.toDouble().isFinite) {
      unawaited(
        prefs.setDouble(
          _PrefsKeys.tintIntensity,
          _clamped(
            tint.toDouble(),
            FilterLimits.minTintIntensity,
            FilterLimits.maxTintIntensity,
          ),
        ),
      );
    }

    final noise = data['noiseIntensity'];
    if (noise is num && noise.toDouble().isFinite) {
      unawaited(
        prefs.setDouble(
          _PrefsKeys.noiseIntensity,
          _clamped(
            noise.toDouble(),
            FilterLimits.minNoiseIntensity,
            FilterLimits.maxNoiseIntensity,
          ),
        ),
      );
    }

    final scale = data['grainScale'];
    if (scale is num && scale.toDouble().isFinite) {
      unawaited(
        prefs.setDouble(
          _PrefsKeys.grainScale,
          _clamped(
            scale.toDouble(),
            FilterLimits.minGrainScale,
            FilterLimits.maxGrainScale,
          ),
        ),
      );
    }

    final animate = data['animateGrain'];
    if (animate is bool) {
      unawaited(prefs.setBool(_PrefsKeys.animateGrain, animate));
    }

    final blend = data['grainBlend'];
    if (blend is int && blend >= 0 && blend < FilterLimits.blendModeCount) {
      unawaited(prefs.setInt(_PrefsKeys.grainBlend, blend));
    }

    final vignette = data['vignetteIntensity'];
    if (vignette is num && vignette.toDouble().isFinite) {
      unawaited(
        prefs.setDouble(
          _PrefsKeys.vignetteIntensity,
          _clamped(
            vignette.toDouble(),
            FilterLimits.minVignetteIntensity,
            FilterLimits.maxVignetteIntensity,
          ),
        ),
      );
    }
    notifyListeners();
  }

  /// Notifies listeners immediately (for the live preview) and pushes the
  /// latest values to the overlay after the user pauses.
  void _scheduleOverlaySync() {
    notifyListeners();
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = Timer(
      _overlaySyncDelay,
      () => unawaited(_pushToOverlay()),
    );
  }

  /// Cancels a pending debounce and pushes the current values right away.
  /// Call this when the app is being backgrounded or the overlay is closing.
  Future<void> flushOverlaySync() async {
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = null;
    await _pushToOverlay();
  }

  /// Retries until the overlay isolate acknowledges the payload. Used right
  /// after the overlay window is created, when its listener may not be ready.
  ///
  /// Pass `requireActive: false` immediately after [enableOverlay]; the native
  /// service may not have reported itself as running yet.
  Future<void> pushOverlayState({
    int attempts = 20,
    Duration retryDelay = const Duration(milliseconds: 50),
    bool requireActive = true,
  }) async {
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = null;
    final payload = toOverlayPayload();
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        if (requireActive && !await _overlayGateway.isActive()) return;
        if (await _overlayGateway.shareData(payload)) return;
      } on Object catch (error) {
        log('Overlay state push failed: $error');
      }
      await Future<void>.delayed(retryDelay);
    }
    log('Overlay state was not acknowledged after $attempts attempts');
  }

  /// Whether the native overlay service is currently running.
  Future<bool> isOverlayActive() async {
    try {
      return await _overlayGateway.isActive();
    } on Object catch (error) {
      log('Unable to query overlay state: $error');
      return false;
    }
  }

  /// Shows the overlay and pushes the current filter once its isolate is
  /// listening. Throws when the platform refuses to create the window.
  Future<void> enableOverlay() async {
    await _overlayGateway.show();
    await pushOverlayState(requireActive: false);
  }

  /// Hides the overlay window. Throws when the platform call fails.
  Future<void> disableOverlay() => _overlayGateway.hide();

  Future<void> _pushToOverlay() async {
    try {
      if (!await _overlayGateway.isActive()) return;
      await _overlayGateway.shareData(toOverlayPayload());
    } on Object catch (error) {
      // The overlay may be closing; the next change will retry.
      log('Overlay sync failed: $error');
    }
  }

  Future<void> resetSettings() async {
    await Future.wait([
      prefs.remove(_PrefsKeys.noiseIntensity),
      prefs.remove(_PrefsKeys.tintColor),
      prefs.remove(_PrefsKeys.tintIntensity),
      prefs.remove(_PrefsKeys.grainScale),
      prefs.remove(_PrefsKeys.animateGrain),
      prefs.remove(_PrefsKeys.grainBlend),
      prefs.remove(_PrefsKeys.vignetteIntensity),
      prefs.remove(_PrefsKeys.excludedApps),
    ]);
    _overlaySyncTimer?.cancel();
    notifyListeners();
    await _pushToOverlay();
  }

  static double _clamped(double value, double min, double max) =>
      value.isFinite ? value.clamp(min, max).toDouble() : min;

  static T _enumAt<T extends Enum>(List<T> values, int? index, T fallback) =>
      index != null && index >= 0 && index < values.length
          ? values[index]
          : fallback;

  @override
  void dispose() {
    _overlaySyncTimer?.cancel();
    super.dispose();
  }
}
