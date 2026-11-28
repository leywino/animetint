import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:animetint/components/grain_vignette_stack.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class OverlayScreen extends StatefulWidget {
  const OverlayScreen({super.key});

  @override
  State<OverlayScreen> createState() => _OverlayScreenState();
}

class _OverlayScreenState extends State<OverlayScreen> {
  StreamSubscription<dynamic>? _subscription;
  Timer? _exclusionCheckTimer;
  bool _isExcluded = false;

  @override
  void initState() {
    super.initState();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );

    // Listen to live updates sent from the main app isolate
    _subscription = FlutterOverlayWindow.overlayListener.listen((event) {
      if (event is String && mounted) {
        try {
          final decoded = jsonDecode(event);
          if (decoded is Map<String, dynamic>) {
            context.read<SettingsProvider>().applyFromPayload(decoded);
          } else if (decoded is Map) {
            context.read<SettingsProvider>().applyFromPayload(
              Map<String, dynamic>.from(decoded),
            );
          }
        } catch (e) {
          log("Overlay sync parse error: $e");
        }
      }
    });

    // Start periodic exclusion check (every 500ms for responsiveness)
    _startExclusionCheck();
    // Initial check
    unawaited(_checkExclusionStatus());
  }

  void _startExclusionCheck() {
    _exclusionCheckTimer?.cancel();
    _exclusionCheckTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(_checkExclusionStatus()),
    );
  }

  Future<void> _checkExclusionStatus() async {
    try {
      // Ask native OverlayService if we're allowed to show the overlay
      // (it checks ExcludedAppsService's SharedPreferences)
      final isAllowed = await FlutterOverlayWindow.shouldShowOverlay();

      if (mounted && _isExcluded != !isAllowed) {
        setState(() {
          _isExcluded = !isAllowed;
        });
      }
    } on Object {
      // If error, assume not excluded
    }
  }

  @override
  void dispose() {
    _exclusionCheckTimer?.cancel();
    final subscription = _subscription;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();

    // If current app is excluded, render nothing (transparent overlay)
    if (_isExcluded) {
      return const Material(
        color: Colors.transparent,
        child: IgnorePointer(
          child: SizedBox.expand(),
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Base Color Tint Layer
            Container(
              color: settings.tintColor.withValues(
                alpha: settings.tintIntensity,
              ),
            ),

            // Grain + Vignette (shader on supported devices, CPU fallback otherwise)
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
    );
  }
}