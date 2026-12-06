/// Download, verify and extract the pinned libwebrtc archive (A6a).
///
/// The order is the point: the bytes are hashed and compared to the pin BEFORE
/// anything is extracted, and an archive that does not match is deleted and
/// fails the build. A locally supplied archive (offline or development) goes
/// through the same check.
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';

import 'libwebrtc_pin.dart';

/// The hook cannot continue. The message says what to do.
final class FacRtcHookException implements Exception {
  FacRtcHookException(this.message);
  final String message;

  @override
  String toString() => 'FacRtcHookException: $message';
}

/// The archive's sha256 or size is not the pinned one.
final class ArchiveVerificationException extends FacRtcHookException {
  ArchiveVerificationException(super.message);
}

/// The file inside the extracted archive that proves the layout.
const _markerFile = '.fac-verified-sha256';

/// An extracted, verified archive on disk.
final class ExtractedLibwebrtc {
  const ExtractedLibwebrtc(this.root);

  /// `<name>/`: holds `lib/libwebrtc.a`, `include/`, `include-libcxx/`,
  /// `shim-compile-flags.txt`.
  final Directory root;

  Uri get libDir => root.uri.resolve('lib/');
  Uri get archiveFile => root.uri.resolve('lib/libwebrtc.a');
  Uri get includeDir => root.uri.resolve('include/');
  Uri get libcxxIncludeDir => root.uri.resolve('include-libcxx/');
  File get compileFlagsFile =>
      File.fromUri(root.uri.resolve('shim-compile-flags.txt'));
}

/// SHA-256 of [file], streamed.
Future<String> sha256OfFile(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

/// Makes the pinned archive available under [cacheDir] and returns it.
///
/// - Reuses an earlier extraction whose marker names the pinned sha256.
/// - Otherwise takes the archive from [localArchive] if given, or downloads it
///   from `pin.url` into the cache (an earlier download is reused only if its
///   sha256 still matches).
/// - Verifies sha256 and size, then extracts with the system `tar` into a
///   scratch directory and moves the result into place.
///
/// [downloader] fetches `pin.url` into a file; tests inject a fake. It must not
/// leave a partial file at the destination. Throws
/// [ArchiveVerificationException] on a mismatch, [FacRtcHookException] for
/// anything else.
Future<ExtractedLibwebrtc> ensureLibwebrtcArchive({
  required LibwebrtcArchivePin pin,
  required Directory cacheDir,
  required Logger logger,
  File? localArchive,
  ArchiveDownloader downloader = downloadArchive,
}) async {
  final finalDir = Directory.fromUri(cacheDir.uri.resolve('${pin.name}/'));
  final marker = File.fromUri(finalDir.uri.resolve(_markerFile));
  if (await marker.exists() &&
      (await marker.readAsString()).trim() == pin.sha256) {
    logger.info('libwebrtc ${pin.version}: using ${finalDir.path}');
    return ExtractedLibwebrtc(finalDir);
  }
  if (await finalDir.exists()) {
    // An interrupted or foreign extraction. Never trust it.
    await finalDir.delete(recursive: true);
  }

  final File archive;
  final bool downloaded;
  if (localArchive != null) {
    if (!await localArchive.exists()) {
      throw FacRtcHookException(
        'The local libwebrtc archive ${localArchive.path} does not exist.',
      );
    }
    archive = localArchive;
    downloaded = false;
    logger.info(
      'libwebrtc ${pin.version}: using local archive ${archive.path}',
    );
  } else {
    archive = File.fromUri(cacheDir.uri.resolve('downloads/${pin.fileName}'));
    downloaded = true;
    if (!await archive.exists() || await sha256OfFile(archive) != pin.sha256) {
      await downloader(pin, archive, logger);
    }
  }

  await _verify(archive, pin, deleteOnMismatch: downloaded);

  // Verified. Only now is anything extracted.
  await cacheDir.create(recursive: true);
  final scratch = await cacheDir.createTemp('extract-');
  try {
    await _extract(archive, scratch);
    final extractedRoot = Directory.fromUri(
      scratch.uri.resolve('${pin.name}/'),
    );
    for (final required in const [
      'lib/libwebrtc.a',
      'include/api/peer_connection_interface.h',
      'include-libcxx/__config_site',
      'shim-compile-flags.txt',
    ]) {
      if (!await File.fromUri(extractedRoot.uri.resolve(required)).exists()) {
        throw FacRtcHookException(
          'The libwebrtc archive ${pin.fileName} is missing $required '
          '(it matched the pinned sha256, so the pin itself is wrong).',
        );
      }
    }
    await File.fromUri(
      extractedRoot.uri.resolve(_markerFile),
    ).writeAsString('${pin.sha256}\n');
    try {
      await extractedRoot.rename(finalDir.path);
    } on FileSystemException {
      // Another hook run finished first. Accept its result if it is valid.
      if (!(await marker.exists() &&
          (await marker.readAsString()).trim() == pin.sha256)) {
        rethrow;
      }
    }
  } finally {
    if (await scratch.exists()) await scratch.delete(recursive: true);
  }
  logger.info('libwebrtc ${pin.version}: extracted to ${finalDir.path}');
  return ExtractedLibwebrtc(finalDir);
}

Future<void> _verify(
  File archive,
  LibwebrtcArchivePin pin, {
  required bool deleteOnMismatch,
}) async {
  final length = await archive.length();
  final actual = await sha256OfFile(archive);
  if (actual != pin.sha256 || length != pin.sizeBytes) {
    if (deleteOnMismatch) await archive.delete();
    throw ArchiveVerificationException(
      'The libwebrtc archive ${archive.path} is not the pinned one: '
      'sha256 $actual ($length bytes), pinned ${pin.sha256} '
      '(${pin.sizeBytes} bytes). Nothing was extracted.',
    );
  }
}

/// Fetches the archive of [pin] into [destination]. Only the destination is
/// ever complete: the bytes go to `<destination>.part`, which is renamed on
/// success and deleted on any failure.
typedef ArchiveDownloader =
    Future<void> Function(
      LibwebrtcArchivePin pin,
      File destination,
      Logger logger,
    );

const _maxRedirects = 8;
const _redirectStatuses = {301, 302, 303, 307, 308};

/// [url] if it is https, otherwise a [FacRtcHookException]. The sha256 pin is
/// what makes the bytes trusted; https keeps the pin's own download private
/// and refuses a downgrade.
Uri requireHttps(Uri url) {
  if (url.scheme != 'https') {
    throw FacRtcHookException(
      'The libwebrtc archive must come over https: $url',
    );
  }
  return url;
}

/// The next URL of a redirect from [current] to [location]: resolved against
/// [current], and https only (an https to http redirect is refused).
Uri resolveRedirect(Uri current, String? location) {
  if (location == null || location.isEmpty) {
    throw FacRtcHookException('Redirect from $current without a Location.');
  }
  return requireHttps(current.resolve(location));
}

/// Copies [source] to [sink], failing as soon as more than [maxBytes] arrived,
/// so a wrong or hostile server cannot fill the disk. Returns the byte count.
Future<int> copyLimited(
  Stream<List<int>> source,
  StreamSink<List<int>> sink,
  int maxBytes,
) async {
  var received = 0;
  await for (final chunk in source) {
    received += chunk.length;
    if (received > maxBytes) {
      throw ArchiveVerificationException(
        'The download is larger than the pinned $maxBytes bytes. Aborted.',
      );
    }
    sink.add(chunk);
  }
  return received;
}

/// The production [ArchiveDownloader]: https only, redirects followed by hand
/// (each hop https), proxy settings from the environment, timeouts, a size cap.
Future<void> downloadArchive(
  LibwebrtcArchivePin pin,
  File destination,
  Logger logger,
) async {
  var url = requireHttps(pin.url);
  await destination.parent.create(recursive: true);
  final partial = File('${destination.path}.part');
  logger.info('libwebrtc ${pin.version}: downloading $url');

  final client = HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment
    ..connectionTimeout = const Duration(seconds: 30);
  try {
    for (var hop = 0; ; hop++) {
      if (hop > _maxRedirects) {
        throw FacRtcHookException('Too many redirects downloading ${pin.url}.');
      }
      final request = await client.getUrl(url);
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      final status = response.statusCode;
      if (_redirectStatuses.contains(status)) {
        await response.drain<void>();
        url = resolveRedirect(
          url,
          response.headers.value(HttpHeaders.locationHeader),
        );
        continue;
      }
      if (status != 200) {
        await response.drain<void>();
        throw FacRtcHookException(
          'Downloading $url failed: HTTP $status. Check the network, or point '
          'hooks.user_defines.flutter_ai_communications_webrtc'
          '.libwebrtc_archive at a local copy.',
        );
      }
      final sink = partial.openWrite();
      try {
        await copyLimited(
          response.timeout(const Duration(seconds: 60)),
          sink,
          pin.sizeBytes,
        );
      } finally {
        await sink.close();
      }
      break;
    }
    await partial.rename(destination.path);
  } on SocketException catch (e) {
    throw FacRtcHookException(
      'Downloading $url failed: ${e.message}. Check the network, or point '
      'hooks.user_defines.flutter_ai_communications_webrtc.libwebrtc_archive '
      'at a local copy.',
    );
  } on TimeoutException {
    throw FacRtcHookException('Downloading $url timed out.');
  } finally {
    client.close(force: true);
    // A failure of any kind leaves no partial file behind.
    if (await partial.exists()) await partial.delete();
  }
}

Future<void> _extract(File archive, Directory into) async {
  final ProcessResult result;
  try {
    // `--no-same-owner` keeps the extracted files owned by the current user.
    // GNU tar (and bsdtar) refuse absolute names and `..` by default. Needs
    // xz on the PATH for GNU tar.
    result = await Process.run('tar', [
      '-xJf',
      archive.path,
      '-C',
      into.path,
      '--no-same-owner',
    ]);
  } on ProcessException catch (e) {
    throw FacRtcHookException(
      'Extracting needs `tar` and `xz` on the PATH (${e.message}). On Ubuntu: '
      'sudo apt install tar xz-utils.',
    );
  }
  if (result.exitCode != 0) {
    throw FacRtcHookException(
      'tar failed to extract ${archive.path} (exit ${result.exitCode}): '
      '${result.stderr}',
    );
  }
}
