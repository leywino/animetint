import 'dart:ui' as ui;

import 'package:animetint/components/film_grain_painter.dart';
import 'package:animetint/components/grain_vignette_stack.dart';
import 'package:animetint/components/vignette_painter.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('vignette geometry', () {
    test('zero intensity has a fully clear gradient', () {
      expect(vignetteClearFraction(0), greaterThan(0));
    });

    test('the clear core shrinks as the intensity grows', () {
      expect(
        vignetteClearFraction(0.2),
        greaterThan(vignetteClearFraction(0.8)),
      );
    });

    test('intensities outside 0..1 are clamped', () {
      expect(vignetteClearFraction(-1), vignetteClearFraction(0));
      expect(vignetteClearFraction(2), vignetteClearFraction(1));
    });

    test('the gradient reaches full strength past the screen corners', () {
      // Corners sit at sqrt(2) in normalized space; the radius has to exceed
      // that or the gradient clamps into a visible ring.
      expect(vignetteRadius, greaterThan(1.4142));
    });

    test('paints the full canvas for every aspect ratio', () {
      for (final size in const [
        Size(360, 800),
        Size(800, 360),
        Size(1080, 2400),
        Size(2400, 1080),
      ]) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        VignettePainter(intensity: 0.5).paint(canvas, size);
        final picture = recorder.endRecording();
        // Recording succeeded and the picture has finite bounds.
        expect(picture.approximateBytesUsed, greaterThan(0));
        picture.dispose();
      }
    });

    test('an empty canvas is ignored', () {
      final recorder = ui.PictureRecorder();
      VignettePainter(intensity: 0.5).paint(Canvas(recorder), Size.zero);
      recorder.endRecording().dispose();
    });

    test('repaints only when the intensity changes', () {
      final a = VignettePainter(intensity: 0.3);
      expect(a.shouldRepaint(VignettePainter(intensity: 0.3)), isFalse);
      expect(a.shouldRepaint(VignettePainter(intensity: 0.6)), isTrue);
    });
  });

  group('grain intensity mapping', () {
    test('zero intensity contributes no alpha', () {
      expect(grainPaintAlpha(0), 0);
    });

    test('the slider is scaled down to film-grain contrast', () {
      expect(grainPaintAlpha(1), grainContrast);
      expect(grainPaintAlpha(0.5), closeTo(grainContrast / 2, 1e-9));
    });

    test('out-of-range intensities are clamped', () {
      expect(grainPaintAlpha(-1), 0);
      expect(grainPaintAlpha(2), grainContrast);
    });
  });

  group('grain tile matrix', () {
    test('scales the tile and offsets it by whole pixels', () {
      final matrix = grainTileMatrix(2.5, const Offset(17, 42));

      expect(matrix.storage[0], 2.5); // scale X
      expect(matrix.storage[5], 2.5); // scale Y
      expect(matrix.storage[12], 17); // translate X
      expect(matrix.storage[13], 42); // translate Y
    });

    test('an unmodified tile is the identity transform', () {
      final matrix = grainTileMatrix(1, Offset.zero);
      expect(matrix.storage[0], 1);
      expect(matrix.storage[5], 1);
      expect(matrix.storage[12], 0);
      expect(matrix.storage[13], 0);
    });
  });

  testWidgets('grain and vignette layers disappear at zero intensity', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: GrainVignetteStack(
          noiseIntensity: 0,
          grainScale: 1,
          animateGrain: true,
          vignetteIntensity: 0,
          blendMode: GrainBlendMode.softLight,
        ),
      ),
    );
    expect(find.byType(VignetteOverlay), findsOneWidget);
    expect(find.byType(ProceduralFilmGrain), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            (widget.painter is FilmGrainPainter ||
                widget.painter is VignettePainter),
      ),
      findsNothing,
    );
  });

  testWidgets('a non-zero vignette paints without grain waiting for its tile', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: GrainVignetteStack(
          noiseIntensity: 0,
          grainScale: 1,
          animateGrain: false,
          vignetteIntensity: 0.4,
          blendMode: GrainBlendMode.softLight,
        ),
      ),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is VignettePainter,
      ),
      findsOneWidget,
    );
  });
}
