import 'dart:math' as math;
import 'dart:typed_data';

/// Deterministic mono PCM16 little-endian sine. Same inputs, same bytes.
Uint8List tonePcm({
  int sampleRate = 24000,
  int milliseconds = 100,
  double hz = 440,
  int amplitude = 8000,
}) {
  final count = sampleRate * milliseconds ~/ 1000;
  final out = Uint8List(count * 2);
  final data = ByteData.sublistView(out);
  for (var i = 0; i < count; i++) {
    final sample = (math.sin(2 * math.pi * hz * i / sampleRate) * amplitude)
        .round();
    data.setInt16(i * 2, sample, Endian.little);
  }
  return out;
}

/// A canonical 44 byte header RIFF/WAVE file around [pcm].
Uint8List wavOf(
  Uint8List pcm, {
  int sampleRate = 24000,
  int channels = 1,
  int bits = 16,
  int audioFormat = 1,
}) {
  final out = Uint8List(44 + pcm.length);
  final data = ByteData.sublistView(out);
  void tag(int offset, String text) =>
      out.setRange(offset, offset + 4, text.codeUnits);
  tag(0, 'RIFF');
  data.setUint32(4, 36 + pcm.length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, audioFormat, Endian.little);
  data.setUint16(22, channels, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * channels * bits ~/ 8, Endian.little);
  data.setUint16(32, channels * bits ~/ 8, Endian.little);
  data.setUint16(34, bits, Endian.little);
  tag(36, 'data');
  data.setUint32(40, pcm.length, Endian.little);
  out.setRange(44, out.length, pcm);
  return out;
}
