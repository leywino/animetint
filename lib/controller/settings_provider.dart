import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:animetint/controller/filter_state.dart';
import 'package:animetint/controller/filter_state_store.dart';
import 'package:animetint/controller/overlay_gateway.dart';
import 'package:animetint/models/filter_preset.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter/services.dart';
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

/// Preferences owned by Flutter only. Everything the native services need lives
/// in the canonical native store instead (see [FilterStateStore]).
abstract final class _PrefsKeys {
  static const theme = 'theme';

  /// Keys written by releases before the native store existed.
  static const legacyFilterKeys = [
    'tint_color',
    'tint_intensity',
    'noise_intensity',
    'grain_scale',
    'animate_grain',
    'grain_blend',
    'vignette_intensity',
    'excluded_apps',
  ];
}

class SettingsProvider extends FilterSettings {
  static const customPresetsKey = 'custom_presets';

  /// Version of the persisted preset document. Older installs stored a bare
  /// JSON list; [loadCustomPresets] still reads that legacy shape.
  static const presetStorageVersion = 1;

  /// Rapid slider changes are coalesced into one native write and one overlay
  /// update instead of one per animation frame.
  static const _overlaySyncDelay = Duration(milliseconds: 80);
  static const _persistDelay = Duration(milliseconds: 120);

  final SharedPreferences prefs;
  final FilterStateStore _store;
  final OverlayGateway _overlayGateway;
  List<FilterPreset> _customPresets = [];
  int _presetRevision = 0;
  int _presetLoadIssueCount = 0;
  Timer? _overlaySyncTimer;
  Timer? _persistTimer;
  bool _loaded = false;

  SettingsProvider(
    this.prefs, {
    OverlayGateway? overlayGateway,
    FilterStateStore? store,
    bool loadPresets = true,
  }) : _overlayGateway = overlayGateway ?? const FlutterOverlayGateway(),
       _store = store ?? const NativeFilterStateStore() {
    if (loadPresets) loadCustomPresets();
  }

  /// Hydrates the in-memory state from the canonical native store, migrating
  /// the legacy `flutter.`-prefixed values on first launch after an upgrade.
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;

    FilterState? stored;
    try {
      stored = await _store.read();
    } on Object catch (error) {
      log('Unable to read stored filter state: $error');
    }

    if (stored == null) {
      final legacy = _readLegacyState();
      stored = legacy ?? FilterState.defaults;
      await _store.write(stored);
      if (legacy != null) await _clearLegacyKeys();
    }
    replaceFilterState(stored, notify: false);
    notifyListeners();
  }

  /// Re-reads the native store. Used when returning to the app after the Quick
  /// Settings tile, the overlay or another native activity changed the values.
  Future<void> refreshFromStore() async {
    // Flush any debounced local write first so the read cannot resurrect older
    // values over a change the user just made.
    if (_persistTimer != null) await _persistNow();
    final stored = await _store.read();
    if (stored == null || stored.approxEquals(filterState)) return;
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = null;
    replaceFilterState(stored);
    await _pushToOverlay();
  }

  FilterState? _readLegacyState() {
    if (!_PrefsKeys.legacyFilterKeys.any(prefs.containsKey)) return null;
    try {
      return FilterState.fromMap({
        'tintColor': prefs.get('tint_color'),
        'tintIntensity': prefs.get('tint_intensity'),
        'noiseIntensity': prefs.get('noise_intensity'),
        'grainScale': prefs.get('grain_scale'),
        'animateGrain': prefs.get('animate_grain'),
        'grainBlend': prefs.get('grain_blend'),
        'vignetteIntensity': prefs.get('vignette_intensity'),
      });
    } on Object catch (error) {
      log('Unable to migrate legacy filter settings: $error');
      return null;
    }
  }

  Future<void> _clearLegacyKeys() async {
    for (final key in _PrefsKeys.legacyFilterKeys) {
      await prefs.remove(key);
    }
  }

  /// Writes the canonical built-in preset definitions to the native store so
  /// the Quick Settings long-press sheet lists exactly the same ids and values
  /// as the app. Called once at startup.
  Future<void> syncBuiltInPresets() async {
    try {
      await NativeFilterStateStore.channel.invokeMethod<void>(
        'writeBuiltInPresets',
        {
          'version': presetStorageVersion,
          'presets': [
            for (final preset in FilterPreset.builtIns)
              {...preset.toJson(), 'isBuiltIn': true},
          ],
        },
      );
    } on MissingPluginException {
      // No native side (tests, desktop).
    } on PlatformException catch (error) {
      log('Unable to sync built-in presets: ${error.message}');
    }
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
    _overlaySyncTimer?.cancel();
    _persistTimer?.cancel();
    replaceFilterState(preset.toFilterState());
    await _persistNow();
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
      preset.toFilterState().approxEquals(filterState);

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
    tintColor: filterState.tintColor,
    tintIntensity: filterState.tintIntensity,
    noiseIntensity: filterState.noiseIntensity,
    grainScale: filterState.grainScale,
    animateGrain: filterState.animateGrain,
    grainBlendMode: filterState.grainBlendMode,
    vignetteIntensity: filterState.vignetteIntensity,
  );

  Future<void> _persistCustomPresets() async {
    final json = jsonEncode({
      'version': presetStorageVersion,
      'presets': _customPresets.map((preset) => preset.toJson()).toList(),
    });
    await prefs.setString(customPresetsKey, json);
  }

  // Filter setters -----------------------------------------------------------

  void _update(FilterState next) {
    if (next.approxEquals(filterState)) return;
    replaceFilterState(next);
    _schedulePersistence();
    _scheduleOverlaySync();
  }

  set tintColor(Color color) =>
      _update(filterState.copyWith(tintColor: color.toARGB32()));

  set tintIntensity(double value) =>
      _update(filterState.copyWith(tintIntensity: value));

  set noiseIntensity(double value) =>
      _update(filterState.copyWith(noiseIntensity: value));

  set grainScale(double value) =>
      _update(filterState.copyWith(grainScale: value));

  set animateGrain(bool value) =>
      _update(filterState.copyWith(animateGrain: value));

  set grainBlendMode(GrainBlendMode mode) =>
      _update(filterState.copyWith(grainBlendMode: mode.index));

  set vignetteIntensity(double value) =>
      _update(filterState.copyWith(vignetteIntensity: value));

  ThemeSettings get theme => _enumAt(
    ThemeSettings.values,
    prefs.getInt(_PrefsKeys.theme),
    ThemeSettings.system,
  );

  set theme(ThemeSettings t) {
    unawaited(prefs.setInt(_PrefsKeys.theme, t.index));
    notifyListeners();
  }

  /// Notifies listeners immediately (for the live preview), then coalesces the
  /// native write and the overlay push.
  void _scheduleOverlaySync() {
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = Timer(
      _overlaySyncDelay,
      () => unawaited(_pushToOverlay()),
    );
  }

  void _schedulePersistence() {
    _persistTimer?.cancel();
    _persistTimer = Timer(_persistDelay, () => unawaited(_persistNow()));
  }

  Future<void> _persistNow() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    await _store.write(filterState);
  }

  /// Cancels pending debounces and writes/pushes the current values right away.
  /// Call this when the app is being backgrounded or the overlay is closing.
  Future<void> flushOverlaySync() async {
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = null;
    await _persistNow();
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
    if (!await _waitForState(active: true)) {
      throw StateError('Overlay service did not start');
    }
    await pushOverlayState();
    // Persisting the preference is best-effort and must not delay the UI.
    unawaited(writeOverlayEnabledPreference(true));
  }

  /// Hides the overlay window. Throws when the platform call fails.
  Future<void> disableOverlay() async {
    await _overlayGateway.hide();
    if (!await _waitForState(active: false)) {
      throw StateError('Overlay service did not stop');
    }
    unawaited(writeOverlayEnabledPreference(false));
  }

  /// Polls [isOverlayActive] until it matches [active]. The service start and
  /// stop are asynchronous, so an immediate read would report the old state and
  /// make the home switch flip back.
  Future<bool> _waitForState({
    required bool active,
    int attempts = 20,
    Duration delay = const Duration(milliseconds: 50),
  }) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (await isOverlayActive() == active) return true;
      await Future<void>.delayed(delay);
    }
    return false;
  }

  /// Whether the user last asked for the overlay to be on. Used to restore the
  /// filter after the process was killed while it was enabled.
  Future<bool> readOverlayEnabledPreference() async {
    try {
      return await NativeFilterStateStore.channel.invokeMethod<bool>(
            'getOverlayEnabled',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      log('Unable to read overlay preference: ${error.message}');
      return false;
    }
  }

  Future<void> writeOverlayEnabledPreference(bool enabled) async {
    try {
      await NativeFilterStateStore.channel.invokeMethod<bool>(
        'setOverlayEnabled',
        {'enabled': enabled},
      );
    } on MissingPluginException {
      // No native side (tests, desktop).
    } on PlatformException catch (error) {
      log('Unable to persist overlay preference: ${error.message}');
    }
  }

  /// Re-enables the overlay when the user had it on but the process (and with
  /// it the service) was killed. No-op when it is already running or was
  /// explicitly disabled.
  Future<bool> restoreOverlayIfEnabled() async {
    if (await isOverlayActive()) return false;
    if (!await readOverlayEnabledPreference()) return false;
    await enableOverlay();
    return true;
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
    _overlaySyncTimer?.cancel();
    _overlaySyncTimer = null;
    replaceFilterState(FilterState.defaults);
    await _persistNow();
    await _pushToOverlay();
  }

  static T _enumAt<T extends Enum>(List<T> values, int? index, T fallback) =>
      index != null && index >= 0 && index < values.length
          ? values[index]
          : fallback;

  @override
  void dispose() {
    _overlaySyncTimer?.cancel();
    _persistTimer?.cancel();
    super.dispose();
  }
}
