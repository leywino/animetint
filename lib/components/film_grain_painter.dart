import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animetint/models/grain_blend_mode.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Deterministic film grain painted from one pre-rendered noise texture.
///
/// The texture is generated once per isolate and tiled by the GPU. Animating
/// the film means moving the tile by a whole random offset 24 times per second,
/// which keeps the grain crisp and costs a single textured rectangle per frame.
class ProceduralFilmGrain extends StatefulWidget {
  final double intensity;
  final double scale;
  final bool animate;
  final GrainBlendMode blendMode;

  const ProceduralFilmGrain({
    super.key,
    required this.intensity,
    required this.scale,
    required this.animate,
    required this.blendMode,
  });

  @override
  State<ProceduralFilmGrain> createState() => _ProceduralFilmGrainState();
}

class _ProceduralFilmGrainState extends State<ProceduralFilmGrain>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const int tileSize = 256;
  static const double _filmFps = 24.0;

  /// Shared by every grain widget in the isolate (overlay + home preview) so the
  /// texture is generated once, and never disposed while the isolate lives.
  static ui.Image? _sharedTile;
  static Future<ui.Image>? _tileFuture;

  final Random _rng = Random();
  final ValueNotifier<Offset> _jitter = ValueNotifier(Offset.zero);
  Ticker? _ticker;
  int _lastFrame = -1;
  bool _appActive = true;

  bool get _shouldAnimate =>
      widget.animate && widget.intensity > 0.001 && _appActive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_ensureTile());
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ProceduralFilmGrain oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    _appActive = active;
    _syncTicker();
  }

  void _syncTicker() {
    if (_shouldAnimate) {
      if (_ticker?.isActive ?? false) return;
      _ticker ??= createTicker(_onTick);
      _lastFrame = -1;
      _ticker!.start();
    } else {
      if (_ticker?.isActive ?? false) _ticker!.stop();
      _lastFrame = -1;
      if (_jitter.value != Offset.zero) _jitter.value = Offset.zero;
    }
  }

  void _onTick(Duration elapsed) {
    final frame =
        (elapsed.inMicroseconds * _filmFps / Duration.microsecondsPerSecond)
            .floor();
    if (frame == _lastFrame) return;
    _lastFrame = frame;
    // Whole-pixel offsets keep the tiled noise crisp instead of interpolating it.
    _jitter.value = Offset(
      _rng.nextInt(tileSize).toDouble(),
      _rng.nextInt(tileSize).toDouble(),
    );
  }

  static Future<ui.Image> _loadTile() {
    final Uint8List pixels = Uint8List(tileSize * tileSize * 4);
    final Random rand = Random(42);

    for (int i = 0; i < pixels.length; i += 4) {
      // Triangular distribution for organic grain rather than harsh TV static.
      final double n = rand.nextDouble() + rand.nextDouble() - 1.0;
      final int lum = n > 0 ? 255 : 0;
      final int alpha = (n.abs() * 255).clamp(0, 255).toInt();

      pixels[i] = lum; // R
      pixels[i + 1] = lum; // G
      pixels[i + 2] = lum; // B
      pixels[i + 3] = alpha;
    }

    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels,
      tileSize,
      tileSize,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  Future<void> _ensureTile() async {
    if (_sharedTile != null) {
      if (mounted) setState(() {});
      return;
    }
    try {
      _sharedTile = await (_tileFuture ??= _loadTile());
    } on Object {
      // Retry on the next mount rather than caching a failed future.
      _tileFuture = null;
      return;
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.dispose();
    _ticker = null;
    _jitter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tile = _sharedTile;
    if (tile == null || widget.intensity <= 0.001) {
      return const SizedBox.shrink();
    }

    return CustomPaint(
      painter: FilmGrainPainter(
        tile: tile,
        intensity: widget.intensity,
        scale: widget.scale,
        jitter: _jitter,
        blendMode: widget.blendMode.toBlendMode(),
      ),
      size: Size.infinite,
    );
  }
}

/// Transform applied to the noise tile: shift by a whole-pixel jitter offset,
/// then scale the texture by the grain size multiplier.
Matrix4 grainTileMatrix(double scale, Offset jitter) =>
    Matrix4.identity()
      ..translateByDouble(jitter.dx, jitter.dy, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);

class FilmGrainPainter extends CustomPainter {
  final ui.Image tile;
  final double intensity;
  final double scale;
  final ValueNotifier<Offset> jitter;
  final BlendMode blendMode;

  FilmGrainPainter({
    required this.tile,
    required this.intensity,
    required this.scale,
    required this.jitter,
    required this.blendMode,
  }) : super(repaint: jitter);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0 || scale <= 0) return;

    final Matrix4 matrix = grainTileMatrix(scale, jitter.value);

    final Paint paint =
        Paint()
          ..shader = ImageShader(
            tile,
            TileMode.repeated,
            TileMode.repeated,
            matrix.storage,
          )
          ..color = Colors.white.withValues(alpha: intensity.clamp(0.0, 1.0))
          ..blendMode = blendMode
          ..filterQuality = FilterQuality.none;

    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant FilmGrainPainter old) =>
      old.intensity != intensity ||
      old.scale != scale ||
      old.blendMode != blendMode ||
      old.tile != tile ||
      old.jitter != jitter;
}
