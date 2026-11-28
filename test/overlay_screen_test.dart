import 'dart:convert';

import 'package:animetint/components/film_grain_painter.dart';
import 'package:animetint/components/overlay.dart';
import 'package:animetint/components/vignette_painter.dart';
import 'package:animetint/controller/filter_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

Widget _harness(FilterSettings settings) {
  return ChangeNotifierProvider<FilterSettings>.value(
    value: settings,
    child: const MaterialApp(home: OverlayScreen()),
  );
}

Finder _fullScreenPainters() => find.byWidgetPredicate(
  (widget) =>
      widget is CustomPaint &&
      (widget.painter is FilmGrainPainter || widget.painter is VignettePainter),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the overlay root is transparent and paints the tint', (
    tester,
  ) async {
    final settings = FilterSettings(
      state: FilterState.defaults.copyWith(tintIntensity: 0.2),
    );
    addTearDown(settings.dispose);

    await tester.pumpWidget(_harness(settings));

    final material = tester.widget<Material>(
      find.byWidgetPredicate((widget) => widget is Material).first,
    );
    expect(material.type, MaterialType.transparency);

    final tint = tester.widget<ColoredBox>(
      find.byWidgetPredicate(
        (widget) => widget is ColoredBox && widget.color.a > 0,
      ),
    );
    expect(tint.color.a, closeTo(0.2, 0.001));
  });

  testWidgets('zero tint intensity paints no tint layer at all', (
    tester,
  ) async {
    final settings = FilterSettings(
      state: FilterState.defaults.copyWith(
        tintIntensity: 0,
        noiseIntensity: 0,
        vignetteIntensity: 0,
      ),
    );
    addTearDown(settings.dispose);

    await tester.pumpWidget(_harness(settings));
    expect(
      find.byWidgetPredicate(
        (widget) => widget is ColoredBox && widget.color.a > 0,
      ),
      findsNothing,
    );
    expect(_fullScreenPainters(), findsNothing);
  });

  testWidgets('a payload from the main isolate updates the overlay', (
    tester,
  ) async {
    final settings = FilterSettings();
    addTearDown(settings.dispose);
    await tester.pumpWidget(_harness(settings));

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await messenger.handlePlatformMessage(
      'x-slayer/overlay_messenger',
      const StringCodec().encodeMessage(
        jsonEncode({
          'tintColor': 0xFF102030,
          'tintIntensity': 0.42,
          'noiseIntensity': 0.31,
          'grainScale': 1.7,
          'animateGrain': true,
          'grainBlend': 2,
          'vignetteIntensity': 0.5,
        }),
      ),
      (_) {},
    );
    await tester.pump();

    expect(settings.filterState.tintColor, 0xFF102030);
    expect(settings.tintIntensity, 0.42);
    expect(settings.grainBlendMode.index, 2);
    expect(settings.vignetteIntensity, 0.5);

    final tint = tester.widget<ColoredBox>(
      find.byWidgetPredicate(
        (widget) => widget is ColoredBox && widget.color.a > 0,
      ),
    );
    expect(tint.color.a, closeTo(0.42, 0.001));
  });

  testWidgets('a malformed payload is ignored without breaking the overlay', (
    tester,
  ) async {
    final settings = FilterSettings();
    addTearDown(settings.dispose);
    await tester.pumpWidget(_harness(settings));

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'x-slayer/overlay_messenger',
          const StringCodec().encodeMessage(jsonEncode('not a map')),
          (_) {},
        );
    await tester.pump();

    expect(settings.filterState, FilterState.defaults);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposing while the noise tile is still loading is safe', (
    tester,
  ) async {
    final settings = FilterSettings(
      state: FilterState.defaults.copyWith(noiseIntensity: 0.2),
    );
    addTearDown(settings.dispose);

    await tester.pumpWidget(_harness(settings));
    // Unmount before the async texture decode completes.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
  });
}
