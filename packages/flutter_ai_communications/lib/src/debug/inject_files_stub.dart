import 'dart:typed_data';

/// Reads one named file from the configured directory. Web has no file system.
Future<({Uint8List? bytes, String? code})> readInjectFile({
  required String directory,
  required String name,
  required int maxBytes,
}) async => (bytes: null, code: 'unsupported');
