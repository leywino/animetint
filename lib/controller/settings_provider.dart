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
  static const theme = 'theme';
}

class SettingsProvider with ChangeNotifier {
  static const customPresetsKey = 'custom_presets';

  static const _defaultTintColor = 0xFFFFB74D;
  static const _defaultTintIntensity = 0.15;
  static const _defaultNoiseIntensity = 0.08;
  static const _defaultGrainScale = 1.0;

  /// Rapid slider changes are coalesced into one overlay update.
  static const _overlaySyncDelay = Duration(milliseconds: 80);

  final SharedPreferences? prefs;
  final OverlayGateway _overlayGateway;
  List<FilterPreset> _customPresets = [];
  int _presetRevision = 0;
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

  /// Loads valid records independently so a damaged record does not discard
  /// other saved presets.
  void loadCustomPresets() {
    final stored = prefs?.getString(customPresetsKey);
    if (stored == null) return;
    try {
      final decoded = jsonDecode(stored);
      if (decoded is! List) return;

      final loaded = <FilterPreset>[];
      final ids = <String>{};
      final names = <String>{
        for (final preset in FilterPreset.builtIns) preset.name.toLowerCase(),
      };
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          final preset = FilterPreset.fromJson(Map<String, dynamic>.from(item));
          if (preset.isBuiltIn || !ids.add(preset.id)) continue;
          if (!names.add(preset.name.toLowerCase())) continue;
          loaded.add(preset);
        } on Object {
          // Skip only the invalid record.
        }
      }
      _customPresets = loaded;
      _presetRevision++;
    } on Object {
      _customPresets = [];
    }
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
    final p = prefs;
    if (p != null) {
      await Future.wait([
        p.setInt(_PrefsKeys.tintColor, preset.tintColor),
        p.setDouble(_PrefsKeys.tintIntensity, preset.tintIntensity),
        p.setDouble(_PrefsKeys.noiseIntensity, preset.noiseIntensity),
        p.setDouble(_PrefsKeys.grainScale, preset.grainScale),
        p.setBool(_PrefsKeys.animateGrain, preset.animateGrain),
        p.setInt(_PrefsKeys.grainBlend, preset.grainBlendMode),
      ]);
    }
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

  FilterPreset _capturePreset(String id, String name) => FilterPreset(
    id: id,
    name: name,
    tintColor: tintColor.toARGB32(),
    tintIntensity: tintIntensity,
    noiseIntensity: noiseIntensity,
    grainScale: grainScale,
    animateGrain: animateGrain,
    grainBlendMode: grainBlendMode.index,
  );

  Future<void> _persistCustomPresets() async {
    final json = jsonEncode(
      _customPresets.map((preset) => preset.toJson()).toList(),
    );
    await prefs?.setString(customPresetsKey, json);
  }

  // Tint Settings
  Color get tintColor =>
      Color(prefs?.getInt(_PrefsKeys.tintColor) ?? _defaultTintColor);

  set tintColor(Color color) {
    prefs?.setInt(_PrefsKeys.tintColor, color.toARGB32());
    _scheduleOverlaySync();
  }

  double get tintIntensity => _clamped(
    prefs?.getDouble(_PrefsKeys.tintIntensity) ?? _defaultTintIntensity,
    FilterLimits.minTintIntensity,
    FilterLimits.maxTintIntensity,
  );

  set tintIntensity(double value) {
    prefs?.setDouble(_PrefsKeys.tintIntensity, value);
    _scheduleOverlaySync();
  }

  // Advanced Noise / Film Grain Settings
  double get noiseIntensity => _clamped(
    prefs?.getDouble(_PrefsKeys.noiseIntensity) ?? _defaultNoiseIntensity,
    FilterLimits.minNoiseIntensity,
    FilterLimits.maxNoiseIntensity,
  );

  set noiseIntensity(double value) {
    prefs?.setDouble(_PrefsKeys.noiseIntensity, value);
    _scheduleOverlaySync();
  }

  double get grainScale => _clamped(
    prefs?.getDouble(_PrefsKeys.grainScale) ?? _defaultGrainScale,
    FilterLimits.minGrainScale,
    FilterLimits.maxGrainScale,
  );

  set grainScale(double value) {
    prefs?.setDouble(_PrefsKeys.grainScale, value);
    _scheduleOverlaySync();
  }

  bool get animateGrain => prefs?.getBool(_PrefsKeys.animateGrain) ?? false;

  set animateGrain(bool value) {
    prefs?.setBool(_PrefsKeys.animateGrain, value);
    _scheduleOverlaySync();
  }

  GrainBlendMode get grainBlendMode => _enumAt(
    GrainBlendMode.values,
    prefs?.getInt(_PrefsKeys.grainBlend),
    GrainBlendMode.softLight,
  );

  set grainBlendMode(GrainBlendMode mode) {
    prefs?.setInt(_PrefsKeys.grainBlend, mode.index);
    _scheduleOverlaySync();
  }

  ThemeSettings get theme => _enumAt(
    ThemeSettings.values,
    prefs?.getInt(_PrefsKeys.theme),
    ThemeSettings.system,
  );

  set theme(ThemeSettings t) {
    prefs?.setInt(_PrefsKeys.theme, t.index);
    notifyListeners();
  }

  Map<String, dynamic> toOverlayPayload() => {
    'tintColor': tintColor.toARGB32(),
    'tintIntensity': tintIntensity,
    'noiseIntensity': noiseIntensity,
    'grainScale': grainScale,
    'animateGrain': animateGrain,
    'grainBlend': grainBlendMode.index,
  };

  void applyFromPayload(Map<String, dynamic> data) {
    final p = prefs;
    if (p != null) {
      final color = data['tintColor'];
      if (color is int) {
        p.setInt(_PrefsKeys.tintColor, color);
      }

      final tint = data['tintIntensity'];
      if (tint is num && tint.toDouble().isFinite) {
        p.setDouble(
          _PrefsKeys.tintIntensity,
          _clamped(
            tint.toDouble(),
            FilterLimits.minTintIntensity,
            FilterLimits.maxTintIntensity,
          ),
        );
      }

      final noise = data['noiseIntensity'];
      if (noise is num && noise.toDouble().isFinite) {
        p.setDouble(
          _PrefsKeys.noiseIntensity,
          _clamped(
            noise.toDouble(),
            FilterLimits.minNoiseIntensity,
            FilterLimits.maxNoiseIntensity,
          ),
        );
      }

      final scale = data['grainScale'];
      if (scale is num && scale.toDouble().isFinite) {
        p.setDouble(
          _PrefsKeys.grainScale,
          _clamped(
            scale.toDouble(),
            FilterLimits.minGrainScale,
            FilterLimits.maxGrainScale,
          ),
        );
      }

      final animate = data['animateGrain'];
      if (animate is bool) {
        p.setBool(_PrefsKeys.animateGrain, animate);
      }

      final blend = data['grainBlend'];
      if (blend is int && blend >= 0 && blend < FilterLimits.blendModeCount) {
        p.setInt(_PrefsKeys.grainBlend, blend);
      }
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
    final p = prefs;
    if (p != null) {
      await Future.wait([
        p.remove(_PrefsKeys.noiseIntensity),
        p.remove(_PrefsKeys.tintColor),
        p.remove(_PrefsKeys.tintIntensity),
        p.remove(_PrefsKeys.grainScale),
        p.remove(_PrefsKeys.animateGrain),
        p.remove(_PrefsKeys.grainBlend),
      ]);
    }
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
