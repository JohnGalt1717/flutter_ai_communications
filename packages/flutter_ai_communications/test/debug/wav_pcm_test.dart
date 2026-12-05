import 'dart:typed_data';

import 'package:flutter_ai_communications/src/debug/wav_pcm.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pcm_fixtures.dart';

void main() {
  test('a mono PCM16 WAV yields its Format and bytes', () {
    final pcm = tonePcm(sampleRate: 16000, milliseconds: 50);
    final parsed = parseWavPcm(wavOf(pcm, sampleRate: 16000));

    expect(parsed.code, isNull);
    expect(parsed.wav!.format, AudioFormat.pcm16le(sampleRate: 16000));
    expect(parsed.wav!.pcm, pcm);
  });

  test('a chunk before data, odd padded, is walked over', () {
    final pcm = tonePcm(milliseconds: 20);
    final plain = wavOf(pcm);
    // Insert a 3 byte (padded to 4) LIST chunk between fmt and data.
    final list = Uint8List.fromList([
      ...'LIST'.codeUnits,
      3,
      0,
      0,
      0,
      1,
      2,
      3,
      0,
    ]);
    final bytes = Uint8List.fromList([
      ...plain.sublist(0, 36),
      ...list,
      ...plain.sublist(36),
    ]);

    expect(parseWavPcm(bytes).wav!.pcm, pcm);
  });

  group('refuses', () {
    final pcm = tonePcm(milliseconds: 20);

    test('a file that is not RIFF/WAVE', () {
      expect(parseWavPcm(Uint8List(8)).code, 'notWav');
      final bytes = wavOf(pcm)..setRange(8, 12, 'AVI '.codeUnits);
      expect(parseWavPcm(bytes).code, 'notWav');
    });

    test('stereo, 8-bit, float and an unsupported rate', () {
      expect(parseWavPcm(wavOf(pcm, channels: 2)).code, 'unsupportedFormat');
      expect(parseWavPcm(wavOf(pcm, bits: 8)).code, 'unsupportedFormat');
      expect(parseWavPcm(wavOf(pcm, audioFormat: 3)).code, 'unsupportedFormat');
      expect(
        parseWavPcm(wavOf(pcm, sampleRate: 12345)).code,
        'unsupportedFormat',
      );
    });

    test('a data chunk longer than the file, empty, or odd', () {
      final longer = wavOf(pcm);
      ByteData.sublistView(longer).setUint32(40, 1 << 30, Endian.little);
      expect(parseWavPcm(longer).code, 'badLength');

      final empty = wavOf(Uint8List(0));
      expect(parseWavPcm(empty).code, 'badLength');

      final odd = wavOf(pcm);
      ByteData.sublistView(odd).setUint32(40, pcm.length - 1, Endian.little);
      expect(parseWavPcm(odd).code, 'badLength');
    });

    test('data before fmt, a short fmt, and a header only', () {
      final bytes = wavOf(pcm);
      final dataFirst = Uint8List.fromList([
        ...bytes.sublist(0, 12),
        ...bytes.sublist(36),
        ...bytes.sublist(12, 36),
      ]);
      expect(parseWavPcm(dataFirst).code, 'badFormat');

      final shortFmt = wavOf(pcm);
      ByteData.sublistView(shortFmt).setUint32(16, 8, Endian.little);
      expect(parseWavPcm(shortFmt).code, 'badFormat');

      expect(parseWavPcm(bytes.sublist(0, 12)).code, 'badFormat');
    });

    test('a chunk size that walks past the end', () {
      final bytes = wavOf(pcm);
      final big = Uint8List.fromList([
        ...bytes.sublist(0, 36),
        ...'JUNK'.codeUnits,
        0xff,
        0xff,
        0xff,
        0xff,
      ]);
      expect(parseWavPcm(big).code, 'badFormat');
    });
  });
}
