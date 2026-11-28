import 'package:animetint/controller/filter_state.dart';
import 'package:animetint/models/filter_limits.dart';
import 'package:material_ui/material_ui.dart';

/// A complete set of AnimeTint filter settings.
class FilterPreset {
  const FilterPreset({
    required this.id,
    required this.name,
    required this.tintColor,
    required this.tintIntensity,
    required this.noiseIntensity,
    required this.grainScale,
    required this.animateGrain,
    required this.grainBlendMode,
    this.vignetteIntensity = 0.0,
    this.isBuiltIn = false,
  });

  final String id;
  final String name;
  final int tintColor;
  final double tintIntensity;
  final double noiseIntensity;
  final double grainScale;
  final bool animateGrain;
  final int grainBlendMode;
  final double vignetteIntensity;

  /// Built-in presets are compiled in and never persisted, so this flag is
  /// intentionally absent from [toJson].
  final bool isBuiltIn;

  Color get color => Color(tintColor);

  /// The filter values this preset applies, in the canonical state shape.
  FilterState toFilterState() => FilterState(
    tintColor: tintColor,
    tintIntensity: tintIntensity,
    noiseIntensity: noiseIntensity,
    grainScale: grainScale,
    animateGrain: animateGrain,
    grainBlendMode: grainBlendMode,
    vignetteIntensity: vignetteIntensity,
  );

  factory FilterPreset.fromFilterState({
    required String id,
    required String name,
    required FilterState state,
    bool isBuiltIn = false,
  }) => FilterPreset(
    id: id,
    name: name,
    tintColor: state.tintColor,
    tintIntensity: state.tintIntensity,
    noiseIntensity: state.noiseIntensity,
    grainScale: state.grainScale,
    animateGrain: state.animateGrain,
    grainBlendMode: state.grainBlendMode,
    vignetteIntensity: state.vignetteIntensity,
    isBuiltIn: isBuiltIn,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'tintColor': tintColor,
    'tintIntensity': tintIntensity,
    'noiseIntensity': noiseIntensity,
    'grainScale': grainScale,
    'animateGrain': animateGrain,
    'grainBlendMode': grainBlendMode,
    'vignetteIntensity': vignetteIntensity,
  };

  factory FilterPreset.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final color = json['tintColor'];
    final tint = json['tintIntensity'];
    final noise = json['noiseIntensity'];
    final scale = json['grainScale'];
    final animate = json['animateGrain'];
    final blend = json['grainBlendMode'];
    final vignette = json['vignetteIntensity'] ?? 0.0;

    if (id is! String ||
        id.trim().isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        color is! int ||
        tint is! num ||
        !tint.toDouble().isFinite ||
        noise is! num ||
        !noise.toDouble().isFinite ||
        scale is! num ||
        !scale.toDouble().isFinite ||
        animate is! bool ||
        blend is! int ||
        vignette is! num ||
        !vignette.toDouble().isFinite) {
      throw const FormatException('Invalid filter preset');
    }

    // Values written by older versions (or by a future version with wider
    // ranges) are clamped instead of dropping the whole preset.
    return FilterPreset(
      id: id,
      name: name.trim(),
      tintColor: color.clamp(0, 0xFFFFFFFF).toInt(),
      tintIntensity:
          tint
              .toDouble()
              .clamp(
                FilterLimits.minTintIntensity,
                FilterLimits.maxTintIntensity,
              )
              .toDouble(),
      noiseIntensity:
          noise
              .toDouble()
              .clamp(
                FilterLimits.minNoiseIntensity,
                FilterLimits.maxNoiseIntensity,
              )
              .toDouble(),
      grainScale:
          scale
              .toDouble()
              .clamp(FilterLimits.minGrainScale, FilterLimits.maxGrainScale)
              .toDouble(),
      animateGrain: animate,
      grainBlendMode: blend.clamp(0, FilterLimits.blendModeCount - 1).toInt(),
      vignetteIntensity:
          vignette
              .toDouble()
              .clamp(
                FilterLimits.minVignetteIntensity,
                FilterLimits.maxVignetteIntensity,
              )
              .toDouble(),
    );
  }

  FilterPreset copyWith({
    String? id,
    String? name,
    int? tintColor,
    double? tintIntensity,
    double? noiseIntensity,
    double? grainScale,
    bool? animateGrain,
    int? grainBlendMode,
    double? vignetteIntensity,
    bool? isBuiltIn,
  }) => FilterPreset(
    id: id ?? this.id,
    name: name ?? this.name,
    tintColor: tintColor ?? this.tintColor,
    tintIntensity: tintIntensity ?? this.tintIntensity,
    noiseIntensity: noiseIntensity ?? this.noiseIntensity,
    grainScale: grainScale ?? this.grainScale,
    animateGrain: animateGrain ?? this.animateGrain,
    grainBlendMode: grainBlendMode ?? this.grainBlendMode,
    vignetteIntensity: vignetteIntensity ?? this.vignetteIntensity,
    isBuiltIn: isBuiltIn ?? this.isBuiltIn,
  );

  static const builtIns = <FilterPreset>[
    FilterPreset(
      id: 'builtin-90s-cel-anime',
      name: '90s Cel Anime',
      tintColor: 0xFFFFCA28,
      tintIntensity: 0.12,
      noiseIntensity: 0.14,
      grainScale: 1.2,
      animateGrain: false,
      grainBlendMode: 0,
      vignetteIntensity: 0.20,
      isBuiltIn: true,
    ),
    FilterPreset(
      id: 'builtin-warm-manga',
      name: 'Warm Manga',
      tintColor: 0xFFFFB74D,
      tintIntensity: 0.22,
      noiseIntensity: 0.08,
      grainScale: 0.8,
      animateGrain: false,
      grainBlendMode: 0,
      vignetteIntensity: 0.10,
      isBuiltIn: true,
    ),
    FilterPreset(
      id: 'builtin-vhs-retro',
      name: 'VHS Retro',
      tintColor: 0xFF4DD0E1,
      tintIntensity: 0.10,
      noiseIntensity: 0.22,
      grainScale: 1.8,
      animateGrain: false,
      grainBlendMode: 0,
      vignetteIntensity: 0.35,
      isBuiltIn: true,
    ),
    FilterPreset(
      id: 'builtin-oled-night',
      name: 'OLED Night',
      tintColor: 0xFF121212,
      tintIntensity: 0.45,
      noiseIntensity: 0.04,
      grainScale: 1.0,
      animateGrain: false,
      grainBlendMode: 0,
      vignetteIntensity: 0.40,
      isBuiltIn: true,
    ),
    FilterPreset(
      id: 'builtin-sunset-lo-fi',
      name: 'Sunset Lo-Fi',
      tintColor: 0xFFFF7043,
      tintIntensity: 0.18,
      noiseIntensity: 0.12,
      grainScale: 1.1,
      animateGrain: false,
      grainBlendMode: 0,
      vignetteIntensity: 0.25,
      isBuiltIn: true,
    ),
  ];
}
