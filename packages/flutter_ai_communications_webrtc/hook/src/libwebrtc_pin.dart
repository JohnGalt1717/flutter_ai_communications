/// The pinned libwebrtc archive the fac_rtc hook builds against (A6a, ADR-0036).
///
/// The archive is built by `tool/webrtc_build/` from unmodified Google
/// libwebrtc and attached to a FAC release. The hook downloads it by URL and
/// accepts it only if its sha256 equals [sha256] here, so the release page is
/// not trusted, only this file is. Change these values only on a milestone
/// bump, in the same change that updates `tool/webrtc_build/pin.env`, rebuilds
/// the archive and republishes the release asset.
library;

/// One pinned archive for one target.
final class LibwebrtcArchivePin {
  const LibwebrtcArchivePin({
    required this.name,
    required this.url,
    required this.sha256,
    required this.sizeBytes,
    required this.version,
  });

  /// The archive's base name, without `.tar.xz`. It is also the single
  /// top-level directory inside the archive.
  final String name;

  /// Where the release asset is downloaded from.
  final Uri url;

  /// Lower-case hex sha256 of the `.tar.xz` file.
  final String sha256;

  /// Exact size of the `.tar.xz` file. A download that exceeds it is aborted
  /// before it can fill the disk.
  final int sizeBytes;

  /// Reported by `fac_rtc_libwebrtc_version()`, for example `m150.7871.6-r2`.
  final String version;

  String get fileName => '$name.tar.xz';
}

/// Linux x64, libwebrtc `branch-heads/7871` (Chrome m150) at
/// `05e02da9d17f5844e84800fa524dd1eb57d7014c`, build revision 2.
final linuxX64Pin = LibwebrtcArchivePin(
  name: 'fac-libwebrtc-m150.7871.6-r2-linux-x64',
  url: Uri.parse(
    'https://github.com/JohnGalt1717/flutter_ai_communications/releases/'
    'download/libwebrtc-m150.7871.6-r2/'
    'fac-libwebrtc-m150.7871.6-r2-linux-x64.tar.xz',
  ),
  sha256: 'eb7f30ad98e3beb961721e67257d934161d6a574795c108bc005527e9b5956be',
  sizeBytes: 12619444,
  version: 'm150.7871.6-r2',
);
