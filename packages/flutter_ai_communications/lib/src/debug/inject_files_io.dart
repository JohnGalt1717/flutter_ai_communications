import 'dart:io';
import 'dart:typed_data';

import 'inject_name.dart';

/// Reads one named file from [directory] and nothing else.
///
/// [name] is a bare file name, never a path: it must match a short safe
/// pattern and contain no `..`. The entry must be a regular file directly in
/// the directory (a symbolic link is refused, even one that points back inside
/// it), and at most [maxBytes] are read, so a file that grows after the check
/// cannot exceed the limit. Failures are short machine codes.
Future<({Uint8List? bytes, String? code})> readInjectFile({
  required String directory,
  required String name,
  required int maxBytes,
}) async {
  if (!isSafeInjectName(name)) {
    return (bytes: null, code: 'badName');
  }
  final String root;
  try {
    root = await Directory(directory).resolveSymbolicLinks();
  } on FileSystemException {
    return (bytes: null, code: 'directoryMissing');
  }
  final path = '$root${Platform.pathSeparator}$name';
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.file) {
    return (bytes: null, code: 'notFound');
  }
  RandomAccessFile? file;
  try {
    file = await File(path).open();
    // Narrows a swap for a symbolic link between the check and the open. A
    // writer to the configured directory can still race it, so the directory
    // must be one the host trusts (ADR-0035).
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return (bytes: null, code: 'notFound');
    }
    final bytes = await file.read(maxBytes + 1);
    if (bytes.length > maxBytes) {
      return (bytes: null, code: 'tooLarge');
    }
    return (bytes: bytes, code: null);
  } on FileSystemException {
    return (bytes: null, code: 'unreadable');
  } finally {
    await file?.close();
  }
}
