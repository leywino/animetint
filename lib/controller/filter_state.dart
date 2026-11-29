import 'package:animetint/models/filter_limits.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:material_ui/material_ui.dart';

/// The seven filter values that define what the overlay paints.
///
/// This is the single canonical representation: the Flutter UI, the overlay
/// engine payload and the native preference store all speak the same keys and
/// the same defaults.
@immutable
class FilterState {
  const FilterState({
    required this.tintColor,
    required this.tintIntensity,
    required this.noiseIntensity,
    required this.grainScale,
    required this.animateGrain,
    required this.grainBlendMode,
    required this.vignetteIntensity,
  });

  static const int defaultTintColor = 0xFFFFB74D;
  static const double defaultTintIntensity = 0.15;
  static const double defaultNoiseIntensity = 0.08;
  static const double defaultGrainScale = 1.0;
  static const double defaultVignetteIntensity = 0.0;

  static const FilterState defaults = FilterState(
    tintColor: defaultTintColor,
    tintIntensity: defaultTintIntensity,
    noiseIntensity: defaultNoiseIntensity,
    grainScale: defaultGrainScale,
    animateGrain: false,
    grainBlendMode: 0,
    vignetteIntensity: defaultVignetteIntensity,
  );

  /// ARGB color, always masked to 32 bits.
  final int tintColor;
  final double tintIntensity;
  final double noiseIntensity;
  final double grainScale;
  final bool animateGrain;

  /// Index into [GrainBlendMode.values].
  final int grainBlendMode;
  final double vignetteIntensity;

  static const List<String> wireKeys = [
    'tintColor',
    'tintIntensity',
    'noiseIntensity',
    'grainScale',
    'animateGrain',
    'grainBlend',
    'vignetteIntensity',
  ];

  int get tintArgb => tintColor & 0xFFFFFFFF;

  bool get hasVisibleTint => tintIntensity > 0.001;

  bool get hasVisibleGrain => noiseIntensity > 0.001;

  bool get hasVisibleVignette => vignetteIntensity > 0.001;

  /// Builds a state from possibly missing or corrupted values, falling back to
  /// [fallback] per key and clamping everything into the supported ranges.
  factory FilterState.fromMap(
    Map<Object?, Object?> values, {
    FilterState fallback = defaults,
  }) {
    double readDouble(String key, double min, double max, double orElse) {
      final value = values[key];
      if (value is num) {
        final double doubleValue = value.toDouble();
        if (doubleValue.isFinite) {
          return doubleValue.clamp(min, max).toDouble();
        }
      }
      return orElse;
    }

    int readInt(String key, int orElse) {
      final value = values[key];
      if (value is int) return value;
      if (value is num && value.isFinite) return value.toInt();
      return orElse;
    }

    final color = readInt('tintColor', fallback.tintColor) & 0xFFFFFFFF;
    final blend = readInt('grainBlend', fallback.grainBlendMode);
    final animate = values['animateGrain'];

    return FilterState(
      tintColor: color,
      tintIntensity: readDouble(
        'tintIntensity',
        FilterLimits.minTintIntensity,
        FilterLimits.maxTintIntensity,
        fallback.tintIntensity,
      ),
      noiseIntensity: readDouble(
        'noiseIntensity',
        FilterLimits.minNoiseIntensity,
        FilterLimits.maxNoiseIntensity,
        fallback.noiseIntensity,
      ),
      grainScale: readDouble(
        'grainScale',
        FilterLimits.minGrainScale,
        FilterLimits.maxGrainScale,
        fallback.grainScale,
      ),
      animateGrain: animate is bool ? animate : fallback.animateGrain,
      grainBlendMode:
          blend >= 0 && blend < FilterLimits.blendModeCount
              ? blend
              : fallback.grainBlendMode,
      vignetteIntensity: readDouble(
        'vignetteIntensity',
        FilterLimits.minVignetteIntensity,
        FilterLimits.maxVignetteIntensity,
        fallback.vignetteIntensity,
      ),
    );
  }

  Map<String, Object?> toMap() => {
    'tintColor': tintColor,
    'tintIntensity': tintIntensity,
    'noiseIntensity': noiseIntensity,
    'grainScale': grainScale,
    'animateGrain': animateGrain,
    'grainBlend': grainBlendMode,
    'vignetteIntensity': vignetteIntensity,
  };

  /// Whether [other] describes the same filter.
  ///
  /// Intensities round-trip through the native store as 32-bit floats, so an
  /// exact comparison would reject a preset the user just applied.
  bool approxEquals(FilterState other) =>
      tintColor == other.tintColor &&
      animateGrain == other.animateGrain &&
      grainBlendMode == other.grainBlendMode &&
      _close(tintIntensity, other.tintIntensity) &&
      _close(noiseIntensity, other.noiseIntensity) &&
      _close(grainScale, other.grainScale) &&
      _close(vignetteIntensity, other.vignetteIntensity);

  static bool _close(double a, double b) => (a - b).abs() < 0.0005;

  FilterState copyWith({
    int? tintColor,
    double? tintIntensity,
    double? noiseIntensity,
    double? grainScale,
    bool? animateGrain,
    int? grainBlendMode,
    double? vignetteIntensity,
  }) {
    return FilterState(
      tintColor: (tintColor ?? this.tintColor) & 0xFFFFFFFF,
      tintIntensity: (tintIntensity ?? this.tintIntensity).clamp(
        FilterLimits.minTintIntensity,
        FilterLimits.maxTintIntensity,
      ),
      noiseIntensity: (noiseIntensity ?? this.noiseIntensity).clamp(
        FilterLimits.minNoiseIntensity,
        FilterLimits.maxNoiseIntensity,
      ),
      grainScale: (grainScale ?? this.grainScale).clamp(
        FilterLimits.minGrainScale,
        FilterLimits.maxGrainScale,
      ),
      animateGrain: animateGrain ?? this.animateGrain,
      grainBlendMode: (grainBlendMode ?? this.grainBlendMode).clamp(
        0,
        FilterLimits.blendModeCount - 1,
      ),
      vignetteIntensity: (vignetteIntensity ?? this.vignetteIntensity).clamp(
        FilterLimits.minVignetteIntensity,
        FilterLimits.maxVignetteIntensity,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FilterState &&
      other.tintColor == tintColor &&
      other.tintIntensity == tintIntensity &&
      other.noiseIntensity == noiseIntensity &&
      other.grainScale == grainScale &&
      other.animateGrain == animateGrain &&
      other.grainBlendMode == grainBlendMode &&
      other.vignetteIntensity == vignetteIntensity;

  @override
  int get hashCode => Object.hash(
    tintColor,
    tintIntensity,
    noiseIntensity,
    grainScale,
    animateGrain,
    grainBlendMode,
    vignetteIntensity,
  );

  @override
  String toString() =>
      'FilterState(tintColor: 0x${tintColor.toRadixString(16)}, '
      'tint: $tintIntensity, grain: $noiseIntensity, scale: $grainScale, '
      'animate: $animateGrain, blend: $grainBlendMode, '
      'vignette: $vignetteIntensity)';
}

/// Read-only view of the current [FilterState] plus the derived getters the
/// overlay widgets use. The overlay isolate owns one of these and only ever
/// receives values through payloads; the main app subclass adds persistence.
class FilterSettings extends ChangeNotifier {
  FilterState _state;

  FilterSettings({FilterState state = FilterState.defaults}) : _state = state;

  FilterState get filterState => _state;

  Color get tintColor => Color(_state.tintColor);

  double get tintIntensity => _state.tintIntensity;

  double get noiseIntensity => _state.noiseIntensity;

  double get grainScale => _state.grainScale;

  bool get animateGrain => _state.animateGrain;

  GrainBlendMode get grainBlendMode =>
      GrainBlendMode.values[_state.grainBlendMode];

  double get vignetteIntensity => _state.vignetteIntensity;

  Map<String, dynamic> toOverlayPayload() =>
      Map<String, dynamic>.from(_state.toMap());

  /// Applies a payload sent through the overlay window channel. Unknown or
  /// corrupted keys leave the corresponding value untouched.
  void applyFromPayload(Map<String, dynamic> data) {
    replaceFilterState(FilterState.fromMap(data, fallback: _state));
  }

  /// Replaces all values and notifies listeners once. No-op when unchanged.
  void replaceFilterState(FilterState value, {bool notify = true}) {
    if (value == _state) return;
    _state = value;
    if (notify) notifyListeners();
  }
}
