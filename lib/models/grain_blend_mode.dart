import 'package:flutter/rendering.dart';

/// Blend modes available for the film grain layer.
///
/// Kept in the model layer so both persisted presets and the settings
/// provider validate against the same list of values.
enum GrainBlendMode { softLight, overlay, multiply, screen }

extension GrainBlendModePaint on GrainBlendMode {
  /// The compositing mode the grain layer is drawn with.
  ///
  /// Single source of truth for the preview and the overlay, so both composite
  /// the grain identically.
  BlendMode toBlendMode() {
    switch (this) {
      case GrainBlendMode.softLight:
        return BlendMode.softLight;
      case GrainBlendMode.overlay:
        return BlendMode.overlay;
      case GrainBlendMode.multiply:
        return BlendMode.multiply;
      case GrainBlendMode.screen:
        return BlendMode.screen;
    }
  }
}
