import 'package:animetint/models/grain_blend_mode.dart';

/// Single source of truth for the ranges accepted by the UI controls and
/// validated when presets are decoded.
///
/// Keep the sliders in `home_screen.dart` and the checks in
/// `FilterPreset.fromJson` wired to these constants so a UI range change can
/// never make previously saved presets unreadable.
abstract final class FilterLimits {
  static const double minTintIntensity = 0.0;
  static const double maxTintIntensity = 0.85;

  static const double minNoiseIntensity = 0.0;
  static const double maxNoiseIntensity = 0.60;

  static const double minGrainScale = 0.5;
  static const double maxGrainScale = 3.0;

  static const double minVignetteIntensity = 0.0;
  static const double maxVignetteIntensity = 1.0;

  static const int maxPresetNameLength = 40;

  static int get blendModeCount => GrainBlendMode.values.length;
}
