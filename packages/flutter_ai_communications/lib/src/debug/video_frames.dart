import 'dart:typed_data';
import 'dart:ui' as ui;

/// Largest injected frame edge, whatever an option asks for (ADR-0035).
const int hardMaxFrameWidth = 1920;

/// Largest injected frame edge, whatever an option asks for.
const int hardMaxFrameHeight = 1080;

/// One decoded frame: [rgba] is `width * height * 4` bytes, row-major.
final class FacDecodedFrame {
  /// Creates a frame.
  const FacDecodedFrame(this.rgba, this.width, this.height);

  /// RGBA bytes.
  final Uint8List rgba;

  /// Pixel width.
  final int width;

  /// Pixel height.
  final int height;
}

/// The size a PNG declares in its header, or null when [bytes] do not start
/// with a PNG signature and an `IHDR` chunk. The size is read before any
/// decoder runs, so a small file that declares a huge raster is refused
/// without allocating it.
({int width, int height})? facPngSize(Uint8List bytes) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < 24) {
    return null;
  }
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) {
      return null;
    }
  }
  // Chunk length (4), then the type: IHDR.
  if (bytes[12] != 0x49 ||
      bytes[13] != 0x48 ||
      bytes[14] != 0x44 ||
      bytes[15] != 0x52) {
    return null;
  }
  final data = ByteData.sublistView(bytes);
  return (width: data.getUint32(16), height: data.getUint32(20));
}

/// Decodes a PNG into RGBA. [code] is a short machine code on failure:
/// `notPng`, `dimensionsTooLarge` or `badImage`.
Future<({FacDecodedFrame? frame, String? code})> facDecodePng(
  Uint8List bytes, {
  int maxWidth = hardMaxFrameWidth,
  int maxHeight = hardMaxFrameHeight,
}) async {
  final size = facPngSize(bytes);
  if (size == null) {
    return (frame: null, code: 'notPng');
  }
  if (size.width < 1 ||
      size.height < 1 ||
      size.width > maxWidth ||
      size.height > maxHeight) {
    return (frame: null, code: 'dimensionsTooLarge');
  }
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    final next = await codec.getNextFrame();
    image = next.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null ||
        image.width != size.width ||
        image.height != size.height ||
        data.lengthInBytes != image.width * image.height * 4) {
      return (frame: null, code: 'badImage');
    }
    return (
      frame: FacDecodedFrame(
        Uint8List.fromList(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        ),
        image.width,
        image.height,
      ),
      code: null,
    );
  } on Object {
    return (frame: null, code: 'badImage');
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// [source] scaled to [width] by [height] by nearest neighbour. The same
/// bytes come back when the size already matches.
Uint8List facScaleRgba(
  Uint8List source,
  int sourceWidth,
  int sourceHeight,
  int width,
  int height,
) {
  if (sourceWidth == width && sourceHeight == height) {
    return source;
  }
  final out = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    final sy = y * sourceHeight ~/ height;
    for (var x = 0; x < width; x++) {
      final sx = x * sourceWidth ~/ width;
      final from = (sy * sourceWidth + sx) * 4;
      final to = (y * width + x) * 4;
      out[to] = source[from];
      out[to + 1] = source[from + 1];
      out[to + 2] = source[from + 2];
      out[to + 3] = source[from + 3];
    }
  }
  return out;
}

/// Bits in the frame counter the test pattern carries.
const int facCounterBits = 16;

/// The frame an injected source shows before anything is injected: eight
/// vertical colour bars, so a downstream consumer sees live, non-black pixels,
/// and a [facCounterBits]-bit frame [counter] along the top edge (most
/// significant bit first, white is one), so a far end can tell frames apart and
/// count them. The counter cells are `width ~/ 32` pixels wide (at least 2); a
/// path narrower than 32 pixels carries no counter.
Uint8List facTestPatternRgba(int width, int height, {int counter = 0}) {
  const bars = [
    [235, 235, 235],
    [235, 235, 16],
    [16, 235, 235],
    [16, 235, 16],
    [235, 16, 235],
    [235, 16, 16],
    [16, 16, 235],
    [32, 32, 32],
  ];
  final out = Uint8List(width * height * 4);
  for (var x = 0; x < width; x++) {
    final bar = bars[x * bars.length ~/ width];
    for (var y = 0; y < height; y++) {
      final at = (y * width + x) * 4;
      out[at] = bar[0];
      out[at + 1] = bar[1];
      out[at + 2] = bar[2];
      out[at + 3] = 255;
    }
  }
  final cell = width ~/ 32;
  if (cell >= 2 && height >= cell) {
    for (var bit = 0; bit < facCounterBits; bit++) {
      final on = (counter >> (facCounterBits - 1 - bit)) & 1 == 1;
      final value = on ? 255 : 0;
      for (var y = 0; y < cell; y++) {
        for (var x = bit * cell; x < (bit + 1) * cell; x++) {
          final at = (y * width + x) * 4;
          out[at] = value;
          out[at + 1] = value;
          out[at + 2] = value;
        }
      }
    }
  }
  return out;
}

/// The counter [facTestPatternRgba] carries in [rgba] (`width * height * 4`
/// bytes), read from the centre of each cell, or null when the frame has none.
int? facReadPatternCounter(Uint8List rgba, int width, int height) {
  final cell = width ~/ 32;
  if (cell < 2 || height < cell || rgba.length != width * height * 4) {
    return null;
  }
  var counter = 0;
  for (var bit = 0; bit < facCounterBits; bit++) {
    final x = bit * cell + cell ~/ 2;
    final y = cell ~/ 2;
    final at = (y * width + x) * 4;
    counter = (counter << 1) | (rgba[at] > 127 ? 1 : 0);
  }
  return counter;
}
