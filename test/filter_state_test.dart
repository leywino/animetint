import 'dart:typed_data';

import 'package:animetint/controller/filter_state.dart';
import 'package:animetint/controller/filter_state_store.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:animetint/models/filter_limits.dart';
import 'package:animetint/models/filter_preset.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FilterState', () {
    test('defaults match the documented values', () {
      expect(FilterState.defaults.tintColor, 0xFFFFB74D);
      expect(FilterState.defaults.tintIntensity, 0.15);
      expect(FilterState.defaults.noiseIntensity, 0.08);
      expect(FilterState.defaults.grainScale, 1.0);
      expect(FilterState.defaults.animateGrain, isFalse);
      expect(FilterState.defaults.grainBlendMode, 0);
      expect(FilterState.defaults.vignetteIntensity, 0.0);
    });

    test('missing keys keep the fallback values', () {
      final state = FilterState.fromMap(const {});
      expect(state, FilterState.defaults);
    });

    test('corrupted values are recovered instead of crashing', () {
      final state = FilterState.fromMap(const {
        'tintColor': 'not a color',
        'tintIntensity': double.nan,
        'noiseIntensity': -4,
        'grainScale': 99,
        'animateGrain': 'yes',
        'grainBlend': 42,
        'vignetteIntensity': double.infinity,
      });

      expect(state.tintColor, FilterState.defaults.tintColor);
      expect(state.tintIntensity, FilterState.defaults.tintIntensity);
      expect(state.noiseIntensity, FilterLimits.minNoiseIntensity);
      expect(state.grainScale, FilterLimits.maxGrainScale);
      expect(state.animateGrain, FilterState.defaults.animateGrain);
      expect(state.grainBlendMode, FilterState.defaults.grainBlendMode);
      expect(state.vignetteIntensity, FilterState.defaults.vignetteIntensity);
    });

    test(
      'colors are masked to 32 bits and round trip through the wire map',
      () {
        final state = FilterState.defaults.copyWith(tintColor: 0x1FFFFB74D);
        expect(state.tintColor, 0xFFFFB74D);
        expect(FilterState.fromMap(state.toMap()), state);
      },
    );

    test('copyWith clamps sliders into their supported ranges', () {
      final state = FilterState.defaults.copyWith(
        tintIntensity: 10,
        noiseIntensity: -1,
        grainScale: 0.1,
        vignetteIntensity: 2,
      );
      expect(state.tintIntensity, FilterLimits.maxTintIntensity);
      expect(state.noiseIntensity, FilterLimits.minNoiseIntensity);
      expect(state.grainScale, FilterLimits.minGrainScale);
      expect(state.vignetteIntensity, FilterLimits.maxVignetteIntensity);
    });

    test('presets and payloads use the same state shape', () {
      const preset = FilterPreset(
        id: 'custom-x',
        name: 'X',
        tintColor: 0xFF112233,
        tintIntensity: 0.2,
        noiseIntensity: 0.1,
        grainScale: 1.5,
        animateGrain: true,
        grainBlendMode: 2,
        vignetteIntensity: 0.4,
      );
      final payload = preset.toFilterState().toMap();
      expect(payload.keys, FilterState.wireKeys);
      expect(FilterState.fromMap(payload), preset.toFilterState());
    });
  });

  test('float storage precision still matches the original state', () {
    final original = FilterState.defaults.copyWith(
      tintIntensity: 0.45,
      vignetteIntensity: 0.4,
      noiseIntensity: 0.04,
    );
    double f32(double value) => (Float32List(1)..[0] = value)[0];
    final roundTripped = original.copyWith(
      tintIntensity: f32(0.45),
      vignetteIntensity: f32(0.4),
      noiseIntensity: f32(0.04),
    );

    expect(roundTripped == original, isFalse);
    expect(roundTripped.approxEquals(original), isTrue);
    expect(
      original.approxEquals(original.copyWith(tintIntensity: 0.5)),
      isFalse,
    );
  });

  group('FilterSettings', () {
    test('payloads update only the keys they contain', () {
      final settings = FilterSettings();
      var notifications = 0;
      settings.addListener(() => notifications++);

      settings.applyFromPayload({'noiseIntensity': 0.3});
      expect(settings.noiseIntensity, 0.3);
      expect(settings.tintIntensity, FilterState.defaults.tintIntensity);
      expect(notifications, 1);

      settings.applyFromPayload({'noiseIntensity': 0.3});
      expect(notifications, 1, reason: 'unchanged values must not notify');
    });

    test('out-of-range payload values are clamped', () {
      final settings = FilterSettings();
      settings.applyFromPayload({'tintIntensity': 5, 'grainBlend': -1});
      expect(settings.tintIntensity, FilterLimits.maxTintIntensity);
      expect(
        settings.grainBlendMode.index,
        FilterState.defaults.grainBlendMode,
      );
    });
  });

  group('SettingsProvider persistence', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('hydrates from the native store', () async {
      final store = MemoryFilterStateStore(
        FilterState.defaults.copyWith(tintIntensity: 0.4, animateGrain: true),
      );
      final provider = SettingsProvider(
        await SharedPreferences.getInstance(),
        store: store,
        loadPresets: false,
      );

      await provider.load();
      expect(provider.tintIntensity, 0.4);
      expect(provider.animateGrain, isTrue);
      provider.dispose();
    });

    test('migrates legacy preferences once and clears them', () async {
      SharedPreferences.setMockInitialValues({
        'tint_color': 0xFF00FF00,
        'tint_intensity': 0.35,
        'noise_intensity': 0.25,
        'grain_scale': 2.0,
        'animate_grain': true,
        'grain_blend': 3,
        'vignette_intensity': 0.45,
      });
      final prefs = await SharedPreferences.getInstance();
      final store = MemoryFilterStateStore();
      final provider = SettingsProvider(
        prefs,
        store: store,
        loadPresets: false,
      );

      await provider.load();
      expect(provider.tintColor.toARGB32(), 0xFF00FF00);
      expect(provider.tintIntensity, 0.35);
      expect(provider.noiseIntensity, 0.25);
      expect(provider.grainScale, 2.0);
      expect(provider.animateGrain, isTrue);
      expect(provider.grainBlendMode.index, 3);
      expect(provider.vignetteIntensity, 0.45);

      expect(store.value, provider.filterState);
      expect(prefs.containsKey('tint_intensity'), isFalse);
      expect(prefs.containsKey('tint_color'), isFalse);
      provider.dispose();
    });

    test('the native store wins over stale legacy values', () async {
      SharedPreferences.setMockInitialValues({'tint_intensity': 0.1});
      final store = MemoryFilterStateStore(
        FilterState.defaults.copyWith(tintIntensity: 0.5),
      );
      final provider = SettingsProvider(
        await SharedPreferences.getInstance(),
        store: store,
        loadPresets: false,
      );

      await provider.load();
      expect(provider.tintIntensity, 0.5);
      expect(store.writes, 0);
      provider.dispose();
    });

    test('rapid slider updates are coalesced into one write', () async {
      final store = MemoryFilterStateStore(FilterState.defaults);
      final provider = SettingsProvider(
        await SharedPreferences.getInstance(),
        store: store,
        loadPresets: false,
      );
      await provider.load();

      provider.tintIntensity = 0.2;
      provider.tintIntensity = 0.25;
      provider.tintIntensity = 0.3;
      expect(store.writes, 0, reason: 'the write is debounced');

      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(store.writes, 1);
      expect(store.value?.tintIntensity, 0.3);
      provider.dispose();
    });

    test('refreshFromStore picks up native edits', () async {
      SharedPreferences.setMockInitialValues({});
      final store = MemoryFilterStateStore(FilterState.defaults);
      final provider = SettingsProvider(
        await SharedPreferences.getInstance(),
        store: store,
        loadPresets: false,
      );
      await provider.load();

      store.value = FilterState.defaults.copyWith(vignetteIntensity: 0.6);
      await provider.refreshFromStore();
      expect(provider.vignetteIntensity, 0.6);
      provider.dispose();
    });
  });

  group('NativeFilterStateStore', () {
    const channel = MethodChannel('com.leywin.animetint/settings');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('reads only the keys stored by the native side', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'readFilterState');
        return <String, Object?>{'tintColor': 0xFF00FF00, 'tintIntensity': 0.4};
      });

      final state = await const NativeFilterStateStore().read();
      expect(state, isNotNull);
      expect(state!.tintColor, 0xFF00FF00);
      expect(state.tintIntensity, 0.4);
      expect(state.noiseIntensity, FilterState.defaults.noiseIntensity);
    });

    test('an empty native store means "not configured yet"', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => {});
      expect(await const NativeFilterStateStore().read(), isNull);
    });

    test('writes all seven canonical keys', () async {
      Map<Object?, Object?>? written;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'writeFilterState');
        written = call.arguments as Map<Object?, Object?>;
        return true;
      });

      const state = FilterState(
        tintColor: 0xFF010203,
        tintIntensity: 0.2,
        noiseIntensity: 0.3,
        grainScale: 1.4,
        animateGrain: true,
        grainBlendMode: 2,
        vignetteIntensity: 0.5,
      );
      await const NativeFilterStateStore().write(state);
      expect(written?.keys, containsAll(FilterState.wireKeys));
      expect(written?['tintColor'], 0xFF010203);
      expect(written?['animateGrain'], isTrue);
    });

    test('missing plugin failures are not fatal', () async {
      messenger.setMockMethodCallHandler(channel, null);
      expect(await const NativeFilterStateStore().read(), isNull);
      await const NativeFilterStateStore().write(FilterState.defaults);
    });
  });
}
