import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Relative radius at which the vignette reaches full strength. Slightly larger
/// than the corner distance (sqrt(2) in normalized space) so the corners are
/// fully darkened without clamping the gradient.
const double vignetteRadius = 1.45;

/// Fraction of [vignetteRadius] that stays completely clear for [intensity].
///
/// The clear core shrinks as the intensity grows, which reads as a deepening
/// vignette while keeping the centre of the screen untouched.
double vignetteClearFraction(double intensity) =>
    (0.62 - 0.32 * intensity.clamp(0.0, 1.0)).clamp(0.0, 1.0);

/// Static edge-darkening overlay that gives the screen a cinematic lens
/// vignette. A single elliptical radial gradient, so it is cheap to paint and
/// never animates on its own.
class VignetteOverlay extends StatelessWidget {
  final double intensity;

  const VignetteOverlay({super.key, required this.intensity});

  @override
  Widget build(BuildContext context) {
    if (intensity <= 0.001) return const SizedBox.shrink();
    return CustomPaint(painter: VignettePainter(intensity: intensity));
  }
}

class VignettePainter extends CustomPainter {
  final double intensity;

  VignettePainter({required this.intensity});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Paint in a normalized space where the visible rect spans [-1, 1] on both
    // axes. The radial gradient is therefore an ellipse that follows the screen
    // aspect ratio instead of a circle that over-darkens the corners.
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 2, size.height / 2);

    final clearFraction = vignetteClearFraction(intensity);
    final paint =
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            vignetteRadius,
            [
              Colors.transparent,
              Colors.transparent,
              Colors.black.withValues(alpha: intensity),
            ],
            [0.0, clearFraction, 1.0],
          );

    canvas.drawRect(const Rect.fromLTRB(-1, -1, 1, 1), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant VignettePainter old) =>
      old.intensity != intensity;
}
