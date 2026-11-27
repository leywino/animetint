import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animetint/models/grain_blend_mode.dart';
import 'package:material_ui/material_ui.dart';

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
    with WidgetsBindingObserver {
  static const int _tileSize = 256;
  static const Duration _frameDuration = Duration(milliseconds: 42); // ~24fps

  ui.Image? _noiseTile;
  final Random _rng = Random();
  final ValueNotifier<Offset> _jitter = ValueNotifier(Offset.zero);
  Timer? _jitterTimer;
  bool _appActive = true;

  bool get _shouldAnimate =>
      widget.animate && widget.intensity > 0.001 && _appActive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_generateNoiseTile());
    _updateJitter();
  }

  @override
  void didUpdateWidget(covariant ProceduralFilmGrain oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateJitter();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    _appActive = active;
    _updateJitter();
  }

  void _updateJitter() {
    if (_shouldAnimate) {
      _startJitter();
    } else {
      _stopJitter();
    }
  }

  void _startJitter() {
    if (_jitterTimer != null) return;
    // 24fps celluloid film cadence.
    _jitterTimer = Timer.periodic(_frameDuration, (_) {
      _jitter.value = Offset(
        _rng.nextDouble() * _tileSize,
        _rng.nextDouble() * _tileSize,
      );
    });
  }

  void _stopJitter() {
    _jitterTimer?.cancel();
    _jitterTimer = null;
    if (_jitter.value != Offset.zero) {
      _jitter.value = Offset.zero;
    }
  }

  Future<void> _generateNoiseTile() async {
    final Uint8List pixels = Uint8List(_tileSize * _tileSize * 4);
    final Random rand = Random(42);

    for (int i = 0; i < pixels.length; i += 4) {
      // Gaussian-like distribution for organic film grain rather than harsh TV static
      final double n = (rand.nextDouble() + rand.nextDouble() - 1.0);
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
      _tileSize,
      _tileSize,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;

    if (!mounted) {
      image.dispose();
      return;
    }
    setState(() => _noiseTile = image);
  }

  BlendMode _mapBlendMode(GrainBlendMode mode) {
    switch (mode) {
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _jitterTimer?.cancel();
    _jitter.dispose();
    _noiseTile?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_noiseTile == null || widget.intensity <= 0.001) {
      return const SizedBox.shrink();
    }

    return CustomPaint(
      painter: _FilmGrainPainter(
        tile: _noiseTile!,
        intensity: widget.intensity,
        scale: widget.scale,
        jitter: _jitter,
        blendMode: _mapBlendMode(widget.blendMode),
      ),
      size: Size.infinite,
    );
  }
}

class _FilmGrainPainter extends CustomPainter {
  final ui.Image tile;
  final double intensity;
  final double scale;
  final ValueNotifier<Offset> jitter;
  final BlendMode blendMode;

  _FilmGrainPainter({
    required this.tile,
    required this.intensity,
    required this.scale,
    required this.jitter,
    required this.blendMode,
  }) : super(repaint: jitter);

  @override
  void paint(Canvas canvas, Size size) {
    final offset = jitter.value;
    final Matrix4 matrix =
        Matrix4.identity()
          ..translateByDouble(offset.dx, offset.dy, 0.0, 1.0)
          ..scaleByDouble(scale, scale, 1.0, 1.0);

    final Paint paint =
        Paint()
          ..shader = ImageShader(
            tile,
            TileMode.repeated,
            TileMode.repeated,
            matrix.storage,
          )
          ..color = Colors.white.withValues(alpha: intensity)
          ..blendMode = blendMode
          ..filterQuality = FilterQuality.low;

    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant _FilmGrainPainter old) =>
      old.intensity != intensity ||
      old.scale != scale ||
      old.blendMode != blendMode ||
      old.tile != tile ||
      old.jitter != jitter;
}
