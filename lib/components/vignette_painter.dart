import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Static edge-darkening overlay that gives the screen a cinematic lens
/// vignette. A single radial gradient, so it is cheap to paint and never
/// animates on its own.
class VignetteOverlay extends StatelessWidget {
  final double intensity;

  const VignetteOverlay({super.key, required this.intensity});

  @override
  Widget build(BuildContext context) {
    if (intensity <= 0.001) return const SizedBox.shrink();
    return CustomPaint(painter: _VignettePainter(intensity: intensity));
  }
}

class _VignettePainter extends CustomPainter {
  final double intensity;

  _VignettePainter({required this.intensity});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final center = Offset(size.width / 2, size.height / 2);
    // Half the diagonal, so full strength lands exactly on the corners rather
    // than clipping early on tall screens.
    final radius = center.distance;
    // Keep a clear core so only the outer band darkens; the clear zone shrinks
    // as intensity grows, which reads as a deepening vignette.
    final clearFraction = (0.85 - 0.55 * intensity).clamp(0.0, 1.0);

    // The overlay is composited over the screen, so partial black alpha darkens
    // the content beneath it rather than painting an opaque disc. The shader
    // supplies the color, so the strength lives in the gradient stops.
    final paint = Paint()
      ..shader = ui.Gradient.radial(
        center,
        radius,
        [
          Colors.transparent,
          Colors.transparent,
          Colors.black.withValues(alpha: intensity),
        ],
        [0.0, clearFraction, 1.0],
      );

    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant _VignettePainter old) =>
      old.intensity != intensity;
}
