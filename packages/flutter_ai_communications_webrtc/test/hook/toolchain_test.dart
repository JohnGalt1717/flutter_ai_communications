// Tests of the toolchain helpers used by hook/build.dart (A6a): the compile
// flags the archive ships, lld discovery, and the exported-symbol check.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

import '../../hook/src/libwebrtc_archive.dart';
import '../../hook/src/toolchain.dart';

const _flags = '''
# gn desc of //pc:peer_connection (linux-x64), all inherited values.
defines
  __STDC_CONSTANT_MACROS
  _FORTIFY_SOURCE=3
  CR_CLANG_REVISION="llvmorg-23-init-10931-g20b6ec66-11"
  _LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE
  WEBRTC_POSIX
cflags_cc
  -Wno-invalid-offsetof
  -std=c++20
  -fno-exceptions
  -fno-rtti
  -nostdinc++
  -isystem../../third_party/libc++/src/include
  --sysroot=../../build/linux/debian_bullseye_amd64-sysroot
  -fvisibility-inlines-hidden
include_dirs
  //
  //third_party/abseil-cpp/
''';

void main() {
  group('parseShimCompileFlags', () {
    test('reads the defines as shipped, values included', () {
      final flags = parseShimCompileFlags(_flags);
      expect(flags.defines['WEBRTC_POSIX'], isNull);
      expect(flags.defines.containsKey('WEBRTC_POSIX'), isTrue);
      expect(flags.defines['_FORTIFY_SOURCE'], '3');
      expect(
        flags.defines['_LIBCPP_HARDENING_MODE'],
        '_LIBCPP_HARDENING_MODE_EXTENSIVE',
      );
      expect(
        flags.defines['CR_CLANG_REVISION'],
        '"llvmorg-23-init-10931-g20b6ec66-11"',
      );
    });

    test('keeps only the language flags, not warnings, sysroot or paths', () {
      expect(parseShimCompileFlags(_flags).cxxFlags, [
        '-std=c++20',
        '-fno-exceptions',
        '-fno-rtti',
        '-fvisibility-inlines-hidden',
      ]);
    });

    test('refuses a file of another layout', () {
      expect(
        () => parseShimCompileFlags('include_dirs\n  //\n'),
        throwsA(isA<FacRtcHookException>()),
      );
    });
  });

  group('findLld', () {
    Future<String?> Function(String) probeOf(Map<String, String> installed) =>
        (exe) async => installed[exe];

    test('parses the major version of every lld flavour', () {
      expect(parseLldMajor('LLD 19.1.7 (compatible with GNU linkers)'), 19);
      expect(
        parseLldMajor('Debian LLD 20.1.2 (compatible with GNU linkers)'),
        20,
      );
      expect(
        parseLldMajor('LLD 23.0.0 (https://x/y 20b6ec6) (compatible)'),
        23,
      );
      expect(parseLldMajor('GNU ld (GNU Binutils) 2.42'), isNull);
    });

    test('takes the first lld of 19 or newer', () async {
      final lld = await findLld(
        probe: probeOf({'ld.lld-20': 'LLD 20.1.0', 'ld.lld-19': 'LLD 19.1.0'}),
      );
      expect(lld.path, 'ld.lld-20');
      expect(lld.major, 20);
    });

    test('skips an lld older than 19', () async {
      final lld = await findLld(
        probe: probeOf({'ld.lld': 'LLD 18.1.3', 'ld.lld-19': 'LLD 19.1.0'}),
      );
      expect(lld.path, 'ld.lld-19');
    });

    test('finds the llvm directory of a versioned install', () async {
      final lld = await findLld(
        probe: probeOf({'/usr/lib/llvm-21/bin/ld.lld': 'LLD 21.1.8'}),
      );
      expect(lld.path, '/usr/lib/llvm-21/bin/ld.lld');
    });

    test('uses the explicit path and never falls back from it', () async {
      final installed = {
        'ld.lld': 'LLD 21.0.0',
        '/opt/lld/bin/ld.lld': 'LLD 23.0.0',
        '/old/ld.lld': 'LLD 17.0.0',
      };
      expect(
        (await findLld(
          explicit: '/opt/lld/bin/ld.lld',
          probe: probeOf(installed),
        )).path,
        '/opt/lld/bin/ld.lld',
      );
      await expectLater(
        findLld(explicit: '/old/ld.lld', probe: probeOf(installed)),
        throwsA(isA<FacRtcHookException>()),
      );
      await expectLater(
        findLld(explicit: '/missing/ld.lld', probe: probeOf(installed)),
        throwsA(isA<FacRtcHookException>()),
      );
    });

    test('says how to get one when the host has none', () async {
      await expectLater(
        findLld(probe: probeOf({'ld.lld': 'LLD 18.1.3'})),
        throwsA(
          isA<FacRtcHookException>().having(
            (e) => e.message,
            'message',
            allOf(contains('apt install lld-19'), contains('lld')),
          ),
        ),
      );
    });
  });

  group('exported symbols', () {
    const nm = '''
000000000028e780 T fac_rtc_abi_version
000000000028e7a0 T fac_rtc_factory_create
000000000028eed0 T fac_rtc_factory_audio_stats@@VER_1
''';

    test('accept a library that exports only fac_rtc_*', () {
      final symbols = parseExportedSymbols(nm);
      expect(symbols, hasLength(3));
      expect(symbols, contains('fac_rtc_factory_audio_stats'));
      expect(leakedSymbols(symbols), isEmpty);
    });

    test('name every symbol that leaks', () {
      final symbols = parseExportedSymbols('''
$nm
0000000000123456 T __cxa_throw
0000000000123460 T _Znwm
0000000000123470 B _ZTISt9exception
''');
      expect(leakedSymbols(symbols), [
        '__cxa_throw',
        '_Znwm',
        '_ZTISt9exception',
      ]);
    });
  });
}
