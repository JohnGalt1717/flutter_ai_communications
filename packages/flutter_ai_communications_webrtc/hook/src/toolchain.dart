/// Toolchain pieces of the fac_rtc hook (A6a): the compile flags the archive
/// ships, the linker, and the exported-symbol check.
library;

import 'dart:io';

import 'libwebrtc_archive.dart';

/// What `shim-compile-flags.txt` of the archive says the shim must compile with.
///
/// The archive is libc++ `std::__Cr`; `_LIBCPP_*`, `WEBRTC_*` and `RTC_*`
/// defines change type layouts, so they are reused as shipped, never retyped.
final class ShimCompileFlags {
  const ShimCompileFlags({required this.defines, required this.cxxFlags});

  /// `NAME` or `NAME=VALUE`, from the `defines` section.
  final Map<String, String?> defines;

  /// The language flags from `cflags_cc` that affect ABI or code shape:
  /// `-std=...`, `-fno-exceptions`, `-fno-rtti`, `-fvisibility-inlines-hidden`.
  /// Warning flags, sysroot and relative include paths are not reused.
  final List<String> cxxFlags;
}

/// Parses `shim-compile-flags.txt`: lines starting with `#` are comments, a
/// line without leading blanks starts a section, indented lines are its items.
ShimCompileFlags parseShimCompileFlags(String text) {
  final defines = <String, String?>{};
  final cxxFlags = <String>[];
  String? section;
  for (final raw in text.split('\n')) {
    final line = raw.trimRight();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (!line.startsWith(RegExp(r'\s'))) {
      section = line.trim();
      continue;
    }
    final item = line.trim();
    switch (section) {
      case 'defines':
        final eq = item.indexOf('=');
        if (eq < 0) {
          defines[item] = null;
        } else {
          defines[item.substring(0, eq)] = item.substring(eq + 1);
        }
      case 'cflags_cc':
        if (item.startsWith('-std=') ||
            item == '-fno-exceptions' ||
            item == '-fno-rtti' ||
            item == '-fvisibility-inlines-hidden') {
          cxxFlags.add(item);
        }
    }
  }
  if (defines.isEmpty || !cxxFlags.any((f) => f.startsWith('-std='))) {
    throw FacRtcHookException(
      'shim-compile-flags.txt has no defines or no -std= flag: the archive '
      'layout changed. Update the hook with the archive.',
    );
  }
  return ShimCompileFlags(defines: defines, cxxFlags: cxxFlags);
}

/// The oldest lld that reads the ELF CREL relocations Chromium's toolchain
/// writes. GNU ld and gold cannot read them at all.
const minimumLldMajor = 19;

/// An lld that can link the archive.
final class LldTool {
  const LldTool(this.path, this.major);
  final String path;
  final int major;
}

/// The major version in `LLD 19.1.0 ...` output, or null.
int? parseLldMajor(String versionOutput) {
  final match = RegExp(r'LLD (\d+)\.').firstMatch(versionOutput);
  return match == null ? null : int.parse(match.group(1)!);
}

/// Runs `<executable> --version`; null when it cannot be run.
typedef VersionProbe = Future<String?> Function(String executable);

Future<String?> runVersionProbe(String executable) async {
  try {
    final result = await Process.run(executable, ['--version']);
    return result.exitCode == 0 ? result.stdout as String : null;
  } on ProcessException {
    return null;
  }
}

/// Finds an `ld.lld` of at least [minimumLldMajor].
///
/// Order: [explicit] (the `lld` user-define; if set it must work, there is no
/// fallback), then `ld.lld` and `ld.lld-N` on the PATH, then
/// `/usr/lib/llvm-N/bin/ld.lld`. The archive does not ship an lld. A host
/// that has none can point [explicit] at the one in the libwebrtc build
/// checkout (`third_party/llvm-build/Release+Asserts/bin/ld.lld` under its
/// `src`), or install one (`sudo apt install lld-19`).
Future<LldTool> findLld({
  String? explicit,
  VersionProbe probe = runVersionProbe,
}) async {
  Future<LldTool?> check(String executable) async {
    final out = await probe(executable);
    final major = out == null ? null : parseLldMajor(out);
    if (major == null) return null;
    return major >= minimumLldMajor ? LldTool(executable, major) : null;
  }

  if (explicit != null) {
    final found = await check(explicit);
    if (found != null) return found;
    final out = await probe(explicit);
    throw FacRtcHookException(
      'The lld user-define "$explicit" is not an ld.lld $minimumLldMajor or '
      'newer (${out == null ? 'it could not be run' : out.split('\n').first}).',
    );
  }
  final candidates = <String>[
    'ld.lld',
    for (var n = 25; n >= minimumLldMajor; n--) 'ld.lld-$n',
    for (var n = 25; n >= minimumLldMajor; n--) '/usr/lib/llvm-$n/bin/ld.lld',
  ];
  for (final candidate in candidates) {
    final found = await check(candidate);
    if (found != null) return found;
  }
  throw FacRtcHookException(
    'No ld.lld $minimumLldMajor or newer was found. The libwebrtc archive is '
    'built with ELF CREL relocations, which GNU ld and gold cannot read. '
    'Install one (Ubuntu: sudo apt install lld-19), or set '
    'hooks.user_defines.flutter_ai_communications_webrtc.lld to the path of an '
    'ld.lld $minimumLldMajor+, for example the one in the libwebrtc build '
    'checkout: <work>/checkout/src/third_party/llvm-build/Release+Asserts/bin/'
    'ld.lld.',
  );
}

/// The dynamic symbols a shared library defines, from `nm -D --defined-only`
/// output (`<addr> <type> <name>`, versioned names as `name@@VER`).
List<String> parseExportedSymbols(String nmOutput) {
  final names = <String>[];
  for (final line in nmOutput.split('\n')) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 3) continue;
    names.add(parts.last.split('@').first);
  }
  return names;
}

/// Symbols that are exported but are not `fac_rtc_*`.
List<String> leakedSymbols(Iterable<String> exported) => [
  for (final s in exported)
    if (!s.startsWith('fac_rtc_')) s,
];

/// Fails the build if [library] exports anything but `fac_rtc_*`. libc++abi's
/// `__cxa_*`, `operator new` and the `std::exception` typeinfo are not
/// namespaced in the archive and must never leak.
Future<void> verifyOnlyFacRtcExported(File library) async {
  final ProcessResult result;
  try {
    result = await Process.run('nm', ['-D', '--defined-only', library.path]);
  } on ProcessException {
    // The export check is what keeps libc++abi's global symbols from
    // interposing the host's libstdc++. A build that cannot run it is not
    // trusted: fail instead of shipping an unchecked library.
    throw FacRtcHookException(
      'The exported symbols of ${library.path} cannot be checked: `nm` '
      '(binutils) is not on the PATH. Install it (Ubuntu: sudo apt install '
      'binutils).',
    );
  }
  if (result.exitCode != 0) {
    throw FacRtcHookException(
      'nm could not read ${library.path}: ${result.stderr}',
    );
  }
  final exported = parseExportedSymbols(result.stdout as String);
  final leaked = leakedSymbols(exported);
  if (exported.isEmpty || leaked.isNotEmpty) {
    throw FacRtcHookException(
      'libfac_rtc must export only fac_rtc_* symbols, but exports '
      '${exported.isEmpty ? 'nothing' : leaked.take(8).join(', ')}.',
    );
  }
}
