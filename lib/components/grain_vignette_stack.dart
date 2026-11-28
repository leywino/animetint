import 'dart:async';
import 'dart:ui' as ui;

import 'package:animetint/components/film_grain_painter.dart';
import 'package:animetint/components/vignette_painter.dart';
import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Film cadence the grain re-seeds at, matching the 42 ms jitter timer the CPU
/// painter used.
const double _grainFps = 24.0;

/// Grain and vignette layers for one overlay, preferring a runtime shader.
///
/// The grain is evaluated per pixel by `shaders/film_grain.frag` when the
/// platform supports runtime effects, and falls back to
/// [ProceduralFilmGrain]'s pre-generated noise tile otherwise. The vignette
/// stays a gradient painter on both paths: it composites as translucent black
/// under `srcOver`, while the grain is neutral at mid gray for
/// `softLight`/`overlay`, so one shader pass cannot serve both.
class GrainVignetteStack extends StatefulWidget {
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
  State<GrainVignetteStack> createState() => _GrainVignetteStackState();
}

class _GrainVignetteStackState extends State<GrainVignetteStack>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  /// Loaded once per isolate and shared by every instance — the live overlay
  /// and the home-screen preview compile the same program.
  static ui.FragmentProgram? _program;
  static bool _programUnavailable = false;
  static Future<void>? _loading;

  /// Seconds since the animation started, already quantized to the film
  /// cadence. Drives the painter through [Listenable] so a new frame never
  /// rebuilds the widget tree.
  final ValueNotifier<double> _elapsed = ValueNotifier<double>(0);

  Ticker? _ticker;
  ui.FragmentShader? _shader;
  int _filmFrame = -1;
  bool _appActive = true;

  bool get _wantsGrain => widget.noiseIntensity > 0.001;

  bool get _wantsAnimation => _wantsGrain && widget.animateGrain && _appActive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_ensureProgramLoaded());
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant GrainVignetteStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    _appActive = active;
    // Stop advancing the field while backgrounded; the overlay is invisible
    // then and an animating shader keeps the compositor ticking.
    _syncTicker();
  }

  static Future<void> _loadProgram() async {
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/film_grain.frag');
    } on Object {
      // No precompiled spirv in the bundle, or the GPU rejects runtime
      // effects. The CPU painter covers both cases from here on.
      _programUnavailable = true;
    } finally {
      _loading = null;
    }
  }

  Future<void> _ensureProgramLoaded() async {
    if (_program != null || _programUnavailable) return;
    await (_loading ??= _loadProgram());
    if (mounted) setState(() {});
  }

  void _syncTicker() {
    if (_wantsAnimation && _program != null) {
      if (_ticker?.isActive ?? false) return;
      _ticker ??= createTicker(_onTick);
      _ticker!.start();
    } else if (_ticker?.isActive ?? false) {
      _ticker!.stop();
    }
  }

  void _onTick(Duration sinceStart) {
    final seconds = sinceStart.inMicroseconds / Duration.microsecondsPerSecond;
    final frame = (seconds * _grainFps).floor();
    if (frame == _filmFrame) return;
    _filmFrame = frame;
    // Pass the frame's start time so the shader's own quantization is exact and
    // the field holds still between film frames instead of drifting.
    _elapsed.value = frame / _grainFps;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.dispose();
    _ticker = null;
    _shader?.dispose();
    _shader = null;
    _elapsed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final program = _program;

    // No shader (still loading, or unsupported device): the CPU stack already
    // animates its own grain.
    if (program == null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          VignetteOverlay(intensity: widget.vignetteIntensity),
          ProceduralFilmGrain(
            intensity: widget.noiseIntensity,
            scale: widget.grainScale,
            animate: widget.animateGrain,
            blendMode: widget.blendMode,
          ),
        ],
      );
    }

    if (!_wantsGrain) {
      return VignetteOverlay(intensity: widget.vignetteIntensity);
    }

    // One uniform buffer reused across frames; setFloat before each draw
    // overwrites the previous values.
    final shader = _shader ??= program.fragmentShader();

    return Stack(
      fit: StackFit.expand,
      children: [
        VignetteOverlay(intensity: widget.vignetteIntensity),
        CustomPaint(
          painter: _ShaderGrainPainter(
            shader: shader,
            intensity: widget.noiseIntensity,
            cellSize: widget.grainScale,
            blendMode: widget.blendMode.toBlendMode(),
            elapsed: _elapsed,
          ),
          size: Size.infinite,
        ),
      ],
    );
  }
}

class _ShaderGrainPainter extends CustomPainter {
  final ui.FragmentShader shader;
  final double intensity;

  /// Grain cell edge in logical pixels, so the shader reproduces the CPU tile's
  /// 1-pixel noise magnified by the same `grainScale` factor.
  final double cellSize;
  final BlendMode blendMode;
  final ValueNotifier<double> elapsed;

  _ShaderGrainPainter({
    required this.shader,
    required this.intensity,
    required this.cellSize,
    required this.blendMode,
    required this.elapsed,
  }) : super(repaint: elapsed);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Indices follow the declaration order in shaders/film_grain.frag:
    // cell_size, strength, time.
    shader
      ..setFloat(0, cellSize)
      ..setFloat(1, intensity)
      ..setFloat(2, elapsed.value);

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = shader
        ..blendMode = blendMode,
    );
  }

  @override
  bool shouldRepaint(covariant _ShaderGrainPainter old) =>
      old.shader != shader ||
      old.intensity != intensity ||
      old.cellSize != cellSize ||
      old.blendMode != blendMode ||
      old.elapsed != elapsed;
}
