import 'dart:typed_data';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// Mono PCM16 little-endian audio read out of a WAV file.
final class WavPcm {
  /// Creates a clip.
  const WavPcm(this.format, this.pcm);

  /// The clip's Format: PCM16 mono at the file's sample rate.
  final AudioFormat format;

  /// The sample bytes.
  final Uint8List pcm;
}

/// Parses a RIFF/WAVE file that holds mono 16-bit PCM, and nothing else.
///
/// Returns the clip, or null with a short machine code in [code]. Every length
/// is checked against the buffer before it is used, and at most
/// [maxChunks] chunks are walked.
({WavPcm? wav, String? code}) parseWavPcm(Uint8List bytes) {
  const maxChunks = 32;
  if (bytes.length < 12 ||
      _tag(bytes, 0) != 'RIFF' ||
      _tag(bytes, 8) != 'WAVE') {
    return (wav: null, code: 'notWav');
  }
  final data = ByteData.sublistView(bytes);
  AudioFormat? format;
  var offset = 12;
  for (
    var chunk = 0;
    chunk < maxChunks && offset + 8 <= bytes.length;
    chunk++
  ) {
    final id = _tag(bytes, offset);
    final size = data.getUint32(offset + 4, Endian.little);
    final body = offset + 8;
    if (id == 'fmt ') {
      if (size < 16 || body + 16 > bytes.length) {
        return (wav: null, code: 'badFormat');
      }
      final audioFormat = data.getUint16(body, Endian.little);
      final channels = data.getUint16(body + 2, Endian.little);
      final rate = data.getUint32(body + 4, Endian.little);
      final bits = data.getUint16(body + 14, Endian.little);
      if (audioFormat != 1 || channels != 1 || bits != 16) {
        return (wav: null, code: 'unsupportedFormat');
      }
      final candidate = AudioFormat.pcm16le(sampleRate: rate);
      if (!candidate.isSupported) {
        return (wav: null, code: 'unsupportedFormat');
      }
      format = candidate;
    } else if (id == 'data') {
      if (format == null) {
        return (wav: null, code: 'badFormat');
      }
      final available = bytes.length - body;
      if (size > available || size.isOdd || size == 0) {
        return (wav: null, code: 'badLength');
      }
      return (
        wav: WavPcm(format, Uint8List.sublistView(bytes, body, body + size)),
        code: null,
      );
    }
    // Chunks are padded to an even size.
    offset = body + size + (size.isOdd ? 1 : 0);
  }
  return (wav: null, code: 'badFormat');
}

String _tag(Uint8List bytes, int offset) =>
    String.fromCharCodes(bytes.sublist(offset, offset + 4));
