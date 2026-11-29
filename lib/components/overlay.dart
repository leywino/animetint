import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;

import 'package:animetint/components/grain_vignette_stack.dart';
import 'package:animetint/controller/filter_state.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Root of the overlay engine.
///
/// The window itself is created and hidden by the native overlay service; this
/// widget only paints the filter. Excluded apps are handled natively, so there
/// is no polling loop here: the window is either composited or not.
class OverlayScreen extends StatefulWidget {
  const OverlayScreen({super.key});

  @override
  State<OverlayScreen> createState() => _OverlayScreenState();
}

class _OverlayScreenState extends State<OverlayScreen>
    with WidgetsBindingObserver {
  StreamSubscription<dynamic>? _subscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscription = FlutterOverlayWindow.overlayListener.listen(
      _applyPayload,
      onError: (Object error) => log('Overlay listener error: $error'),
    );
  }

  void _applyPayload(dynamic event) {
    if (!mounted) return;
    Object? decoded = event;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } on FormatException catch (error) {
        log('Overlay sync decode error: $error');
        return;
      }
    }
    if (decoded is! Map) return;
    try {
      context.read<FilterSettings>().applyFromPayload(
        Map<String, dynamic>.from(decoded),
      );
    } on Object catch (error) {
      log('Overlay sync apply error: $error');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The native service pauses the engine when the overlay is hidden or an
    // excluded app is in front; the grain ticker follows this state.
    debugPrint('Overlay lifecycle: $state');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<FilterSettings>();
    final tintIntensity = settings.tintIntensity;

    return Material(
      // MaterialType.transparency paints nothing and, unlike a transparent
      // Material, does not create a clipped physical-shape layer over the
      // window surface.
      type: MaterialType.transparency,
      child: IgnorePointer(
        child: SizedBox.expand(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (tintIntensity > 0.001)
                ColoredBox(
                  color: settings.tintColor.withValues(alpha: tintIntensity),
                ),
              GrainVignetteStack(
                noiseIntensity: settings.noiseIntensity,
                grainScale: settings.grainScale,
                animateGrain: settings.animateGrain,
                vignetteIntensity: settings.vignetteIntensity,
                blendMode: settings.grainBlendMode,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
