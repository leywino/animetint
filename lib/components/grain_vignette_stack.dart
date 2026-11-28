import 'package:animetint/components/film_grain_painter.dart';
import 'package:animetint/components/vignette_painter.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter/widgets.dart';

/// Grain and vignette layers drawn above the tint layer.
///
/// Both children paint their own translucent pixels directly onto the overlay
/// surface. Nothing here saves a backdrop layer, so pixels outside the painted
/// circles/rectangles keep the window's transparent background instead of
/// picking up an offscreen buffer's opaque background.
class GrainVignetteStack extends StatelessWidget {
  final double noiseIntensity;
  final double grainScale;
  final bool animateGrain;
  final double vignetteIntensity;
  final GrainBlendMode blendMode;

  const GrainVignetteStack({
    super.key,
    required this.noiseIntensity,
    required this.grainScale,
    required this.animateGrain,
    required this.vignetteIntensity,
    required this.blendMode,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        VignetteOverlay(intensity: vignetteIntensity),
        ProceduralFilmGrain(
          intensity: noiseIntensity,
          scale: grainScale,
          animate: animateGrain,
          blendMode: blendMode,
        ),
      ],
    );
  }
}
