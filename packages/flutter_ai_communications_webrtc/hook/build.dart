/// Native Assets build hook of the WebRTC Transport plugin (A6a phase 2,
/// ADR-0036).
///
/// On Linux x64, when enabled, it downloads the library's own unmodified
/// libwebrtc archive (pinned by sha256), compiles `src/fac_rtc.cc` against its
/// headers and shipped compile flags, and links ONE shared library, `fac_rtc`,
/// that exports only `fac_rtc_*`. It does nothing on any other OS (Windows is
/// A6a phase 3) and is never run for web.
///
/// Enable it in the pubspec of the app or workspace root (hooks cannot read
/// environment variables other than PATH and a few more, so this is the only
/// switch):
///
/// ```yaml
/// hooks:
///   user_defines:
///     flutter_ai_communications_webrtc:
///       fac_rtc: true                     # required: builds fac_rtc on Linux
///       libwebrtc_archive: /path/a.tar.xz # optional: offline copy, still verified
///       lld: /path/to/ld.lld              # optional: an lld >= 19
/// ```
///
/// It is off by default in this phase: no Dart code consumes `fac_rtc` yet
/// (A6b does), and a host should not need clang, lld 19 and the network for
/// nothing. See README.md and tool/webrtc_build/README.md.
library;

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

import 'src/libwebrtc_archive.dart';
import 'src/libwebrtc_pin.dart';
import 'src/toolchain.dart';

const _package = 'flutter_ai_communications_webrtc';

/// The asset id Dart code binds with `@Native`:
/// `package:flutter_ai_communications_webrtc/src/native/fac_rtc_bindings.dart`.
const _assetName = 'src/native/fac_rtc_bindings.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    // Hook stdout and stderr are shown by `flutter build -v` and on failure.
    Logger.root.level = Level.INFO;
    Logger.root.onRecord.listen(
      (r) => stderr.writeln('[fac_rtc] ${r.message}'),
    );
    final logger = Logger('fac_rtc_hook');

    // Linux only. No-op on every other target OS.
    if (code.targetOS != OS.linux) return;

    final enabled = input.userDefines['fac_rtc'];
    if (enabled != null && enabled is! bool) {
      throw FacRtcHookException(
        'hooks.user_defines.$_package.fac_rtc must be true or false.',
      );
    }
    if (enabled != true) {
      logger.info(
        'fac_rtc is not built (off by default). Set '
        'hooks.user_defines.$_package.fac_rtc: true to build it.',
      );
      return;
    }
    if (code.targetArchitecture != Architecture.x64) {
      throw FacRtcHookException(
        'fac_rtc is built for Linux x64 only; the target is '
        '${code.targetArchitecture}. A libwebrtc archive for it does not '
        'exist yet.',
      );
    }

    final archiveDefine = input.userDefines.path('libwebrtc_archive');
    final lldDefine = input.userDefines['lld'];
    if (lldDefine != null && lldDefine is! String) {
      throw FacRtcHookException(
        'hooks.user_defines.$_package.lld must be a path.',
      );
    }
    final lldUri = input.userDefines.path('lld');

    // Find the linker first: fail before a 12 MB download if there is none.
    final lld = await findLld(explicit: lldUri?.toFilePath());
    logger.info('linking with ${lld.path} (LLD ${lld.major})');

    final pin = linuxX64Pin;
    final libwebrtc = await ensureLibwebrtcArchive(
      pin: pin,
      cacheDir: Directory.fromUri(
        input.outputDirectoryShared.resolve('libwebrtc/'),
      ),
      logger: logger,
      localArchive: archiveDefine == null ? null : File.fromUri(archiveDefine),
    );
    final flags = parseShimCompileFlags(
      await libwebrtc.compileFlagsFile.readAsString(),
    );
    final versionScript = input.packageRoot.resolve('src/fac_rtc.map');
    final includes = [
      libwebrtc.includeDir,
      libwebrtc.includeDir.resolve('third_party/abseil-cpp/'),
      libwebrtc.includeDir.resolve('third_party/libyuv/include/'),
      libwebrtc.includeDir.resolve('third_party/boringssl/src/include/'),
    ];

    final builder = CBuilder.library(
      name: 'fac_rtc',
      assetName: _assetName,
      sources: const [
        'src/fac_rtc.cc',
        'src/fac_rtc.h',
        'src/fac_audio_device.h',
      ],
      includes: [for (final i in includes) i.toFilePath()],
      defines: {
        ...flags.defines,
        'FAC_RTC_LIBWEBRTC_VERSION': '"${pin.version}"',
      },
      // Language.c plus `-x c++`: with Language.cpp the builder would add
      // `-l stdc++`, and libstdc++ must never be linked into fac_rtc (the
      // archive carries its own libc++ and libc++abi).
      flags: [
        '-x',
        'c++',
        ...flags.cxxFlags,
        '-fvisibility=hidden',
        // The archive's libc++ headers (std::__Cr), not the host's.
        '-nostdinc++',
        '-isystem',
        libwebrtc.libcxxIncludeDir.toFilePath(),
        '-Wno-nullability-completeness',
        '-Wno-unknown-warning-option',
        // Chromium objects carry ELF CREL relocations: lld 19+ only.
        '--ld-path=${lld.path}',
        '-nostdlib++',
        '-Wl,--exclude-libs,ALL',
        '-Wl,--version-script=${versionScript.toFilePath()}',
        '-Wl,-Bsymbolic',
        '-Wl,-z,defs',
        '-Wl,-z,relro,-z,now',
        '-Wl,--gc-sections',
        '-Wl,--as-needed',
        '-Wl,--strip-all',
        '-pthread',
      ],
      libraryDirectories: [libwebrtc.libDir.toFilePath()],
      libraries: const ['webrtc', 'dl', 'm'],
    );
    await builder.run(input: input, output: output, logger: logger);

    output.dependencies.addAll([versionScript, ?archiveDefine, ?lldUri]);

    await verifyOnlyFacRtcExported(
      File.fromUri(
        input.outputDirectory.resolve(
          OS.linux.libraryFileName('fac_rtc', DynamicLoadingBundled()),
        ),
      ),
    );
  });
}
