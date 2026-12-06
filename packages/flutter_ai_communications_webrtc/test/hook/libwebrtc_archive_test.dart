// Tests of the archive download, verification and extraction used by
// hook/build.dart (A6a). The archives here are tiny stand-ins with the layout
// the hook requires; the real pinned archive is exercised by the CI job.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

import '../../hook/src/libwebrtc_archive.dart';
import '../../hook/src/libwebrtc_pin.dart';

const _name = 'fac-libwebrtc-test-linux-x64';

/// Builds `<dir>/<_name>.tar.xz` holding the layout the hook checks for.
Future<File> _makeArchive(Directory dir) async {
  final tree = Directory('${dir.path}/tree/$_name')
    ..createSync(recursive: true);
  for (final f in const [
    'lib/libwebrtc.a',
    'include/api/peer_connection_interface.h',
    'include-libcxx/__config_site',
    'shim-compile-flags.txt',
  ]) {
    File('${tree.path}/$f')
      ..createSync(recursive: true)
      ..writeAsStringSync('stand-in $f\n');
  }
  final archive = File('${dir.path}/$_name.tar.xz');
  final result = await Process.run('tar', [
    '-cJf',
    archive.path,
    '-C',
    '${dir.path}/tree',
    _name,
  ]);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return archive;
}

LibwebrtcArchivePin _pinFor(File archive, {Uri? url, String? sha}) {
  final bytes = archive.readAsBytesSync();
  return LibwebrtcArchivePin(
    name: _name,
    url: url ?? Uri.parse('https://example.invalid/$_name.tar.xz'),
    sha256: sha ?? sha256.convert(bytes).toString(),
    sizeBytes: bytes.length,
    version: 'test',
  );
}

void main() {
  final logger = Logger('test');
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fac-archive-test-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('the pin', () {
    test('is a well-formed https release asset', () {
      expect(linuxX64Pin.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(linuxX64Pin.url.scheme, 'https');
      expect(linuxX64Pin.url.pathSegments.last, linuxX64Pin.fileName);
      expect(linuxX64Pin.name, contains(linuxX64Pin.version));
      expect(linuxX64Pin.sizeBytes, greaterThan(1 << 20));
    });
  });

  group('a local archive', () {
    test('that matches the pin is extracted, marked and reused', () async {
      final archive = await _makeArchive(tmp);
      final pin = _pinFor(archive);
      final cache = Directory('${tmp.path}/cache');

      final first = await ensureLibwebrtcArchive(
        pin: pin,
        cacheDir: cache,
        logger: logger,
        localArchive: archive,
      );
      expect(File.fromUri(first.archiveFile).existsSync(), isTrue);
      expect(
        File(
          '${first.root.path}/.fac-verified-sha256',
        ).readAsStringSync().trim(),
        pin.sha256,
      );

      // A second call must not need the archive at all.
      archive.deleteSync();
      final second = await ensureLibwebrtcArchive(
        pin: pin,
        cacheDir: cache,
        logger: logger,
      );
      expect(second.root.path, first.root.path);
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test('with another sha256 fails and nothing is extracted', () async {
      final archive = await _makeArchive(tmp);
      final pin = _pinFor(archive, sha: '0' * 64);
      final cache = Directory('${tmp.path}/cache');

      await expectLater(
        ensureLibwebrtcArchive(
          pin: pin,
          cacheDir: cache,
          logger: logger,
          localArchive: archive,
        ),
        throwsA(isA<ArchiveVerificationException>()),
      );
      expect(Directory('${cache.path}/${pin.name}').existsSync(), isFalse);
      // A local file is the caller's: it is not deleted.
      expect(archive.existsSync(), isTrue);
      if (cache.existsSync()) {
        expect(
          cache.listSync().whereType<Directory>().map((d) => d.path),
          isNot(anyElement(contains('extract-'))),
        );
      }
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test('with the right hash but another size fails', () async {
      final archive = await _makeArchive(tmp);
      final good = _pinFor(archive);
      final pin = LibwebrtcArchivePin(
        name: good.name,
        url: good.url,
        sha256: good.sha256,
        sizeBytes: good.sizeBytes + 1,
        version: good.version,
      );
      await expectLater(
        ensureLibwebrtcArchive(
          pin: pin,
          cacheDir: Directory('${tmp.path}/cache'),
          logger: logger,
          localArchive: archive,
        ),
        throwsA(isA<ArchiveVerificationException>()),
      );
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test('that is missing is reported', () async {
      final archive = await _makeArchive(tmp);
      await expectLater(
        ensureLibwebrtcArchive(
          pin: _pinFor(archive),
          cacheDir: Directory('${tmp.path}/cache'),
          logger: logger,
          localArchive: File('${tmp.path}/nope.tar.xz'),
        ),
        throwsA(isA<FacRtcHookException>()),
      );
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test(
      'whose earlier extraction has no valid marker is extracted again',
      () async {
        final archive = await _makeArchive(tmp);
        final pin = _pinFor(archive);
        final cache = Directory('${tmp.path}/cache');
        final stale = Directory('${cache.path}/${pin.name}')
          ..createSync(recursive: true);
        File('${stale.path}/planted').writeAsStringSync('not from the archive');

        final result = await ensureLibwebrtcArchive(
          pin: pin,
          cacheDir: cache,
          logger: logger,
          localArchive: archive,
        );
        expect(File('${result.root.path}/planted').existsSync(), isFalse);
        expect(File.fromUri(result.archiveFile).existsSync(), isTrue);
      },
      skip: Platform.isWindows ? 'needs tar and xz' : false,
    );
  });

  group('a download', () {
    late HttpServer server;
    late Uint8List served;
    late int status;

    setUp(() async {
      status = 200;
      served = Uint8List(0);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        request.response.statusCode = status;
        request.response.add(served);
        request.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    Uri url() => Uri.parse('http://127.0.0.1:${server.port}/$_name.tar.xz');

    test('is verified, extracted and kept for the next run', () async {
      final archive = await _makeArchive(tmp);
      served = archive.readAsBytesSync();
      final pin = _pinFor(archive, url: url());
      final cache = Directory('${tmp.path}/cache');

      final result = await ensureLibwebrtcArchive(
        pin: pin,
        cacheDir: cache,
        logger: logger,
      );
      expect(File.fromUri(result.archiveFile).existsSync(), isTrue);
      expect(
        File('${cache.path}/downloads/${pin.fileName}').existsSync(),
        isTrue,
      );
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test('of other bytes fails, is deleted and nothing is extracted', () async {
      final archive = await _makeArchive(tmp);
      final pin = _pinFor(archive, url: url());
      // Same length, other content: only the sha256 can tell.
      served = Uint8List.fromList(
        List<int>.generate(archive.lengthSync(), (i) => i & 0xff),
      );
      final cache = Directory('${tmp.path}/cache');

      await expectLater(
        ensureLibwebrtcArchive(pin: pin, cacheDir: cache, logger: logger),
        throwsA(isA<ArchiveVerificationException>()),
      );
      expect(
        File('${cache.path}/downloads/${pin.fileName}').existsSync(),
        isFalse,
      );
      expect(Directory('${cache.path}/${pin.name}').existsSync(), isFalse);
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test('longer than the pinned size is aborted', () async {
      final archive = await _makeArchive(tmp);
      final pin = _pinFor(archive, url: url());
      served = Uint8List(archive.lengthSync() + 4096);
      await expectLater(
        ensureLibwebrtcArchive(
          pin: pin,
          cacheDir: Directory('${tmp.path}/cache'),
          logger: logger,
        ),
        throwsA(isA<ArchiveVerificationException>()),
      );
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);

    test('answered with an HTTP error fails', () async {
      final archive = await _makeArchive(tmp);
      status = 404;
      await expectLater(
        ensureLibwebrtcArchive(
          pin: _pinFor(archive, url: url()),
          cacheDir: Directory('${tmp.path}/cache'),
          logger: logger,
        ),
        throwsA(
          isA<FacRtcHookException>().having(
            (e) => e.message,
            'message',
            contains('404'),
          ),
        ),
      );
    }, skip: Platform.isWindows ? 'needs tar and xz' : false);
  });

  test('a plain http url that is not loopback is refused', () async {
    final archive = await _makeArchive(tmp);
    await expectLater(
      ensureLibwebrtcArchive(
        pin: _pinFor(
          archive,
          url: Uri.parse('http://example.invalid/a.tar.xz'),
        ),
        cacheDir: Directory('${tmp.path}/cache'),
        logger: logger,
      ),
      throwsA(isA<FacRtcHookException>()),
    );
  }, skip: Platform.isWindows ? 'needs tar and xz' : false);
}
