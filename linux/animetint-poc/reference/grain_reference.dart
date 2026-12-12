// Reference values extracted from the same algorithm the Android app runs
// (lib/components/film_grain_painter.dart -> _loadTile), using the real Dart
// VM dart:math Random(42) so the Rust port can be checked for parity.
import 'dart:math';
import 'dart:typed_data';

void main() {
  // 1) Raw PRNG stream.
  final r = Random(42);
  final doubles = <double>[];
  for (var i = 0; i < 10; i++) {
    doubles.add(r.nextDouble());
  }
  print('DOUBLES=${doubles.map((d) => d.toStringAsFixed(17)).join(",")}');

  // 2) The exact tile generation from the app.
  final rand = Random(42);
  final pixels = Uint8List(256 * 256 * 4);
  for (int i = 0; i < pixels.length; i += 4) {
    final double n = rand.nextDouble() + rand.nextDouble() - 1.0;
    final int lum = n > 0 ? 255 : 0;
    final int alpha = (n.abs() * 255).clamp(0, 255).toInt();
    pixels[i] = lum;
    pixels[i + 1] = lum;
    pixels[i + 2] = lum;
    pixels[i + 3] = alpha;
  }

  final alphas = <int>[];
  final lums = <int>[];
  var sum = 0;
  var white = 0;
  for (int i = 0; i < 65536; i++) {
    final a = pixels[i * 4 + 3];
    final l = pixels[i * 4];
    sum += a;
    if (l == 255) white++;
    if (i < 8) {
      alphas.add(a);
      lums.add(l);
    }
  }
  print('ALPHA8=${alphas.join(",")}');
  print('LUM8=${lums.join(",")}');
  print('ALPHA_SUM=$sum');
  print('WHITE_COUNT=$white');
  print('TILE_LEN=${pixels.length}');
}
