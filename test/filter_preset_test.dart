import 'dart:convert';
import 'dart:ui' show Color;

import 'package:animetint/controller/filter_state.dart';
import 'package:animetint/controller/filter_state_store.dart';
import 'package:animetint/controller/overlay_gateway.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:animetint/models/filter_limits.dart';
import 'package:animetint/models/filter_preset.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preset JSON round trips the complete filter configuration', () {
    const preset = FilterPreset(
      id: 'custom-1',
      name: 'Paper',
      tintColor: 0xFF123456,
      tintIntensity: 0.23,
      noiseIntensity: 0.31,
      grainScale: 1.7,
      animateGrain: true,
      grainBlendMode: 2,
      vignetteIntensity: 0.55,
    );

    final decoded = FilterPreset.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(preset.toJson())) as Map),
    );
    expect(decoded.toJson(), preset.toJson());
  });

  test('preset copyWith replaces every field', () {
    const preset = FilterPreset(
      id: 'custom-1',
      name: 'Paper',
      tintColor: 0xFF123456,
      tintIntensity: 0.2,
      noiseIntensity: 0.3,
      grainScale: 1.7,
      animateGrain: false,
      grainBlendMode: 0,
    );

    final updated = preset.copyWith(
      id: 'custom-2',
      name: 'Ink',
      tintColor: 0xFF000000,
      tintIntensity: 0.4,
      noiseIntensity: 0.5,
      grainScale: 2.0,
      animateGrain: true,
      grainBlendMode: 3,
      vignetteIntensity: 0.7,
      isBuiltIn: true,
    );
    expect(updated.id, 'custom-2');
    expect(updated.name, 'Ink');
    expect(updated.tintColor, 0xFF000000);
    expect(updated.tintIntensity, 0.4);
    expect(updated.noiseIntensity, 0.5);
    expect(updated.grainScale, 2.0);
    expect(updated.animateGrain, isTrue);
    expect(updated.grainBlendMode, 3);
    expect(updated.vignetteIntensity, 0.7);
    expect(updated.isBuiltIn, isTrue);
  });

  test('defaults are used when nothing is stored', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = SettingsProvider(await SharedPreferences.getInstance());

    expect(provider.tintColor.toARGB32(), 0xFFFFB74D);
    expect(provider.tintIntensity, 0.15);
    expect(provider.noiseIntensity, 0.08);
    expect(provider.grainScale, 1.0);
    expect(provider.animateGrain, isFalse);
    expect(provider.grainBlendMode, GrainBlendMode.softLight);
    expect(provider.vignetteIntensity, 0.0);
    expect(provider.theme, ThemeSettings.system);
    provider.dispose();
  });

  test('out-of-range enum prefs fall back to defaults', () async {
    SharedPreferences.setMockInitialValues({'grain_blend': 99, 'theme': -1});
    final provider = SettingsProvider(await SharedPreferences.getInstance());

    expect(provider.grainBlendMode, GrainBlendMode.softLight);
    expect(provider.theme, ThemeSettings.system);
    provider.dispose();
  });

  test(
    'loads valid custom records when another stored record is malformed',
    () async {
      SharedPreferences.setMockInitialValues({
        SettingsProvider.customPresetsKey: jsonEncode([
          const FilterPreset(
            id: 'good',
            name: 'Good preset',
            tintColor: 0xFFFFAA00,
            tintIntensity: 0.2,
            noiseIntensity: 0.1,
            grainScale: 1,
            animateGrain: false,
            grainBlendMode: 0,
          ).toJson(),
          {'id': 'broken', 'name': 'Broken'},
        ]),
      });
      final provider = SettingsProvider(await SharedPreferences.getInstance());

      expect(provider.customPresets.map((preset) => preset.name), [
        'Good preset',
      ]);
      provider.dispose();
    },
  );

  test(
    'applying a preset persists every setting and syncs active overlay once',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final gateway = _FakeOverlayGateway();
      final store = MemoryFilterStateStore();
      final provider = SettingsProvider(
        prefs,
        overlayGateway: gateway,
        store: store,
      );

      const preset = FilterPreset(
        id: 'test',
        name: 'Test',
        tintColor: 0xFFABCDEF,
        tintIntensity: 0.42,
        noiseIntensity: 0.35,
        grainScale: 2.2,
        animateGrain: true,
        grainBlendMode: 3,
        vignetteIntensity: 0.3,
      );
      await provider.applyPreset(preset);

      expect(store.writes, 1);
      expect(store.value, preset.toFilterState());
      expect(provider.toOverlayPayload(), {
        'tintColor': 0xFFABCDEF,
        'tintIntensity': 0.42,
        'noiseIntensity': 0.35,
        'grainScale': 2.2,
        'animateGrain': true,
        'grainBlend': 3,
        'vignetteIntensity': 0.3,
      });
      expect(gateway.activeChecks, 1);
      expect(gateway.shares, 1);
      expect(gateway.lastPayload, provider.toOverlayPayload());

      provider.dispose();
    },
  );

  test('rapid changes are coalesced into a single overlay sync', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final gateway = _FakeOverlayGateway();
    final provider = SettingsProvider(prefs, overlayGateway: gateway);

    provider.tintIntensity = 0.2;
    provider.noiseIntensity = 0.1;
    provider.grainScale = 1.5;

    expect(gateway.shares, 0);
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(gateway.shares, 1);
    expect(gateway.lastPayload?['tintIntensity'], 0.2);
    expect(gateway.lastPayload?['noiseIntensity'], 0.1);
    expect(gateway.lastPayload?['grainScale'], 1.5);
    provider.dispose();
  });

  test('does not push to the overlay when it is inactive', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final gateway = _FakeOverlayGateway(active: false);
    final provider = SettingsProvider(prefs, overlayGateway: gateway);

    provider.tintIntensity = 0.3;
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(gateway.activeChecks, 1);
    expect(gateway.shares, 0);
    provider.dispose();
  });

  test(
    'applyFromPayload ignores bad types and clamps out-of-range values',
    () async {
      SharedPreferences.setMockInitialValues({});
      final provider = SettingsProvider(await SharedPreferences.getInstance());

      provider.applyFromPayload({
        'tintColor': 'not-a-color',
        'tintIntensity': 2.0,
        'noiseIntensity': -1.0,
        'grainScale': double.nan,
        'animateGrain': 'yes',
        'grainBlend': 99,
      });

      expect(provider.tintColor.toARGB32(), 0xFFFFB74D);
      expect(provider.tintIntensity, FilterLimits.maxTintIntensity);
      expect(provider.noiseIntensity, FilterLimits.minNoiseIntensity);
      expect(provider.grainScale, 1.0);
      expect(provider.animateGrain, isFalse);
      expect(provider.grainBlendMode, GrainBlendMode.softLight);
      provider.dispose();
    },
  );

  test(
    'custom presets save, survive reload, rename, update and delete',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final provider = SettingsProvider(prefs);
      final saved = await provider.saveCurrentAsPreset('  Reading  ');

      expect(saved?.name, 'Reading');
      expect(await provider.saveCurrentAsPreset('reading'), isNull);
      final reloaded = SettingsProvider(prefs);
      expect(reloaded.customPresets.single.name, 'Reading');

      reloaded.replaceFilterState(
        reloaded.filterState.copyWith(tintIntensity: 0.6),
      );
      await reloaded.updatePreset(saved!.id);
      expect(reloaded.customPresets.single.tintIntensity, 0.6);
      expect(await reloaded.renamePreset(saved.id, 'New name'), isTrue);
      expect(await reloaded.renamePreset(saved.id, '  '), isFalse);
      expect(await reloaded.deletePreset(saved.id), isTrue);
      expect(reloaded.customPresets, isEmpty);

      expect(
        await reloaded.updatePreset(FilterPreset.builtIns.first.id),
        isFalse,
      );
      expect(
        await reloaded.renamePreset(FilterPreset.builtIns.first.id, 'Changed'),
        isFalse,
      );
      expect(
        await reloaded.deletePreset(FilterPreset.builtIns.first.id),
        isFalse,
      );
      provider.dispose();
      reloaded.dispose();
    },
  );

  test('an out-of-range stored preset is clamped instead of discarded', () {
    final preset = FilterPreset.fromJson({
      'id': 'legacy',
      'name': 'Legacy',
      'tintColor': -5,
      'tintIntensity': 2,
      'noiseIntensity': -1,
      'grainScale': 99,
      'animateGrain': true,
      'grainBlendMode': 99,
    });

    expect(preset.tintColor, 0);
    expect(preset.tintIntensity, FilterLimits.maxTintIntensity);
    expect(preset.noiseIntensity, FilterLimits.minNoiseIntensity);
    expect(preset.grainScale, FilterLimits.maxGrainScale);
    expect(preset.grainBlendMode, FilterLimits.blendModeCount - 1);
  });

  test('versioned preset documents load and are rewritten on save', () async {
    const preset = FilterPreset(
      id: 'custom-versioned',
      name: 'Versioned',
      tintColor: 0xFF112233,
      tintIntensity: 0.2,
      noiseIntensity: 0.1,
      grainScale: 1,
      animateGrain: false,
      grainBlendMode: 0,
    );
    SharedPreferences.setMockInitialValues({
      SettingsProvider.customPresetsKey: jsonEncode({
        'version': SettingsProvider.presetStorageVersion,
        'presets': [preset.toJson()],
      }),
    });
    final prefs = await SharedPreferences.getInstance();
    final provider = SettingsProvider(prefs);

    expect(provider.customPresets.single.id, preset.id);
    await provider.saveCurrentAsPreset('Another');
    final stored =
        jsonDecode(prefs.getString(SettingsProvider.customPresetsKey)!)
            as Map<String, dynamic>;
    expect(stored['version'], SettingsProvider.presetStorageVersion);
    expect((stored['presets'] as List<dynamic>), hasLength(2));
    provider.dispose();
  });

  test('invalid records are reported and cleared on request', () async {
    SharedPreferences.setMockInitialValues({
      SettingsProvider.customPresetsKey: jsonEncode([
        {'id': 'broken', 'name': 'Broken'},
      ]),
    });
    final prefs = await SharedPreferences.getInstance();
    final provider = SettingsProvider(prefs);

    expect(provider.presetLoadIssueCount, 1);
    await provider.clearPresetLoadIssues();
    expect(provider.presetLoadIssueCount, 0);
    final stored =
        jsonDecode(prefs.getString(SettingsProvider.customPresetsKey)!)
            as Map<String, dynamic>;
    expect(stored['presets'] as List<dynamic>, isEmpty);
    provider.dispose();
  });

  test(
    'flushOverlaySync sends the pending debounced state immediately',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final gateway = _FakeOverlayGateway();
      final store = MemoryFilterStateStore();
      final provider = SettingsProvider(
        prefs,
        overlayGateway: gateway,
        store: store,
      );

      provider.tintIntensity = 0.2;
      expect(gateway.shares, 0);
      await provider.flushOverlaySync();

      expect(gateway.shares, 1);
      expect(gateway.lastPayload?['tintIntensity'], 0.2);
      provider.dispose();
    },
  );

  test('enableOverlay shows the window and pushes the first payload', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final gateway = _FakeOverlayGateway(active: false);
    final provider = SettingsProvider(prefs, overlayGateway: gateway);

    await provider.enableOverlay();

    expect(gateway.shows, 1);
    expect(gateway.shares, 1);
    expect(gateway.lastPayload, provider.toOverlayPayload());

    await provider.disableOverlay();
    expect(gateway.hides, 1);
    provider.dispose();
  });

  test('activePreset tracks exact matches and modified settings', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = SettingsProvider(await SharedPreferences.getInstance());

    expect(provider.activePreset, isNull);
    final preset = FilterPreset.builtIns.first;
    await provider.applyPreset(preset);
    expect(provider.activePreset?.id, preset.id);

    provider.tintIntensity =
        preset.tintIntensity == FilterLimits.maxTintIntensity
            ? FilterLimits.minTintIntensity
            : FilterLimits.maxTintIntensity;
    expect(provider.activePreset, isNull);
    provider.dispose();
  });

  test('a deleted preset can be restored at its original position', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = SettingsProvider(await SharedPreferences.getInstance());
    final first = await provider.saveCurrentAsPreset('First');
    await provider.saveCurrentAsPreset('Second');
    final index = provider.customPresets.indexWhere(
      (preset) => preset.id == first!.id,
    );

    await provider.deletePreset(first!.id);
    expect(provider.customPresets.map((preset) => preset.name), ['Second']);

    expect(await provider.restorePreset(first, index: index), isTrue);
    expect(provider.customPresets.map((preset) => preset.name), [
      'First',
      'Second',
    ]);
    provider.dispose();
  });

  test('built-in preset values remain unchanged', () {
    expect(FilterPreset.builtIns.map((preset) => preset.name), [
      '90s Cel Anime',
      'Warm Manga',
      'VHS Retro',
      'OLED Night',
      'Sunset Lo-Fi',
    ]);
    expect(FilterPreset.builtIns.map((preset) => preset.tintColor), [
      const Color(0xFFFFCA28).toARGB32(),
      const Color(0xFFFFB74D).toARGB32(),
      const Color(0xFF4DD0E1).toARGB32(),
      const Color(0xFF121212).toARGB32(),
      const Color(0xFFFF7043).toARGB32(),
    ]);
    expect(FilterPreset.builtIns.map((preset) => preset.tintIntensity), [
      0.12,
      0.22,
      0.10,
      0.45,
      0.18,
    ]);
    expect(FilterPreset.builtIns.map((preset) => preset.noiseIntensity), [
      0.14,
      0.08,
      0.22,
      0.04,
      0.12,
    ]);
    expect(FilterPreset.builtIns.map((preset) => preset.grainScale), [
      1.2,
      0.8,
      1.8,
      1.0,
      1.1,
    ]);
  });
}

class _FakeOverlayGateway implements OverlayGateway {
  _FakeOverlayGateway({this.active = true});

  bool active;
  int activeChecks = 0;
  int shares = 0;
  int shows = 0;
  int hides = 0;
  Map<String, dynamic>? lastPayload;

  @override
  Future<bool> isActive() async {
    activeChecks++;
    return active;
  }

  @override
  Future<bool> shareData(Map<String, dynamic> payload) async {
    shares++;
    lastPayload = payload;
    return true;
  }

  @override
  Future<void> show() async {
    shows++;
    active = true;
  }

  @override
  Future<void> hide() async {
    hides++;
    active = false;
  }
}
