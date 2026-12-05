// Guard for the Debug harness (ADR-0035): the injected capture source, its
// `ext.fac.*` extensions and `FakeCommunicationsPlatform` must exist only in
// debug builds and tests, never in a release app.
//
//   dart tool/debug_harness_guard.dart source             static source check
//   dart tool/debug_harness_guard.dart selftest           proves the check fails on bad trees
//   dart tool/debug_harness_guard.dart release [--skip-build]
//       builds the example for Linux in RELEASE, then fails when the AOT
//       output holds any marker; control strings prove the search can read it
//   dart tool/debug_harness_guard.dart profile [--skip-build]
//       the same search over a PROFILE build: MUST 21 forbids the harness there
//   dart tool/debug_harness_guard.dart canary [--skip-build]
//       builds (or reads) the example's debug build and fails unless every
//       harness marker is found in its kernel: the search can find a marker
//   dart tool/debug_harness_guard.dart all                source, selftest, release, profile, canary
//
// Run from the repository root. The marker list is tool/debug_harness_markers.txt.
// Exit 0 clean, 1 a finding, 2 usage or environment.

import 'dart:convert';
import 'dart:io';

const debugFolder = 'packages/flutter_ai_communications/lib/src/debug/';
const debugLibrary = 'packages/flutter_ai_communications/lib/debug.dart';
const hostFile = 'example/lib/main.dart';
const markersPath = 'tool/debug_harness_markers.txt';
const testSupportLib = 'packages/flutter_ai_communications_test_support/lib/';
const platformInterfaceFile =
    'packages/flutter_ai_communications_platform_interface/lib/src/'
    'flutter_ai_communications_platform.dart';
const decoratorFile = '${debugFolder}debug_endpoint_platform.dart';
const forwardingFile = '${debugFolder}forwarding_platform.dart';

/// Platform members `DebugEndpointPlatform` may leave forwarded: they close,
/// pause, read state or listen to an event stream, and cannot open a device.
/// A member that is not here and not overridden by the decorator fails the
/// source check, so a newly added platform member cannot default to forwarding.
const forwardedMembers = {
  'platformName',
  'observesCapabilitiesAfterStart',
  'lastNativeFormats',
  'stopNative',
  'pauseNative',
  'isolation',
  'processorUnavailable',
  'lastIsolation',
  'pathCoverage',
  'audioFocus',
  'osRouteChanges',
  'lastObservedRoute',
  'stopCameraNative',
  'pollCameraNative',
  'attachProductionVideoPathNative',
  'attachScreenProductionVideoPathNative',
  'videoSurfaces',
  'lastVideoSurface',
  'detachProductionVideoPathNative',
  'detachScreenProductionVideoPathNative',
  'lastNativeVideoFormat',
  'lastCameraFrameCount',
  'lastCameraLiveFrames',
  'endScreenPickNative',
  'screenPreviewReady',
  'stopScreenShareNative',
  'lastScreenSurface',
  'screenSurfaces',
  'lastScreenNativeFormat',
  'lastScreenUnavailableReason',
};
const exampleDir = 'example';
const examplePubspecName = 'flutter_ai_communications_example';

/// Strings every release build holds, so a clean marker count is not a read
/// of an empty or stripped file. Each is a class the example links.
const releaseControls = ['CommunicationsManager', 'StartReady'];

/// A Dart `main` return value is not the process exit code, so exit explicitly.
Future<void> main(List<String> args) async {
  final code = await run(args);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}

Future<int> run(List<String> args) async {
  final command = args.isEmpty ? 'all' : args.first;
  final skipBuild = args.contains('--skip-build');
  final root = Directory.current;
  final findings = <String>[];
  switch (command) {
    case 'source':
      findings.addAll(checkSource(root));
    case 'selftest':
      findings.addAll(selfTest());
    case 'release':
      findings.addAll(
        await checkAot(root, mode: 'release', skipBuild: skipBuild),
      );
    case 'profile':
      findings.addAll(
        await checkAot(root, mode: 'profile', skipBuild: skipBuild),
      );
    case 'canary':
      findings.addAll(await checkCanary(root, skipBuild: skipBuild));
    case 'all':
      findings.addAll(checkSource(root));
      findings.addAll(selfTest());
      findings.addAll(
        await checkAot(root, mode: 'release', skipBuild: skipBuild),
      );
      findings.addAll(
        await checkAot(root, mode: 'profile', skipBuild: skipBuild),
      );
      findings.addAll(await checkCanary(root, skipBuild: skipBuild));
    default:
      stderr.writeln(
        'Usage: debug_harness_guard.dart source | selftest | '
        'release [--skip-build] | profile [--skip-build] | canary [--skip-build] | all',
      );
      return 2;
  }
  for (final finding in findings) {
    stderr.writeln('FINDING: $finding');
  }
  stdout.writeln(
    findings.isEmpty
        ? 'debug harness guard: clean'
        : 'debug harness guard: ${findings.length} finding(s)',
  );
  return findings.isEmpty ? 0 : 1;
}

// ---------------------------------------------------------------- markers

List<String> readMarkers(Directory root) {
  final file = File('${root.path}/$markersPath');
  if (!file.existsSync()) {
    return const [];
  }
  return [
    for (final line in file.readAsLinesSync())
      if (line.trim().isNotEmpty && !line.trim().startsWith('#')) line.trim(),
  ];
}

/// How many times [needle] occurs in [haystack], byte for byte.
int countOccurrences(String haystack, String needle) {
  var count = 0;
  var from = 0;
  while (true) {
    final at = haystack.indexOf(needle, from);
    if (at < 0) {
      return count;
    }
    count++;
    from = at + needle.length;
  }
}

String _latin1(File file) =>
    latin1.decode(file.readAsBytesSync(), allowInvalid: true);

// ----------------------------------------------------------------- source

const _skipDirs = {
  'build',
  '.dart_tool',
  '.git',
  '.worktrees',
  'ephemeral',
  '.symlinks',
  'Pods',
  'node_modules',
  '.pub-cache',
};

/// Every `.dart` file of the packages and the example, as a posix path
/// relative to [root]. The guard's own tool folder is not app code.
List<String> dartFiles(Directory root) {
  final out = <String>[];
  void walk(Directory dir, String prefix) {
    for (final entity in dir.listSync(followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .last;
      if (entity is Directory) {
        if (!_skipDirs.contains(name)) {
          walk(entity, '$prefix$name/');
        }
      } else if (entity is File && name.endsWith('.dart')) {
        out.add('$prefix$name');
      }
    }
  }

  for (final base in ['packages', exampleDir]) {
    final dir = Directory('${root.path}/$base');
    if (dir.existsSync()) {
      walk(dir, '$base/');
    }
  }
  out.sort();
  return out;
}

bool _isTest(String path) =>
    path.startsWith('test/') ||
    path.contains('/test/') ||
    path.startsWith('integration_test/') ||
    path.contains('/integration_test/');

bool _inDebugFolder(String path) => path.startsWith(debugFolder);

/// The repository path a URI in [from] resolves to, or null when it names a
/// package this repository does not hold.
String? _resolve(String from, String uri) {
  if (uri.startsWith('package:')) {
    final rest = uri.substring('package:'.length);
    final slash = rest.indexOf('/');
    if (slash < 0) {
      return null;
    }
    return 'packages/${rest.substring(0, slash)}/lib/${rest.substring(slash + 1)}';
  }
  if (uri.contains(':')) {
    return null;
  }
  final resolved = Uri.parse('/$from').resolve(uri).path;
  return resolved.startsWith('/') ? resolved.substring(1) : resolved;
}

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

String _stripComments(String source) => source
    .split('\n')
    .map((l) => l.replaceFirst(RegExp(r'//.*$'), ''))
    .join('\n');

/// The instance members of the platform interface class, by name.
Set<String> platformMembers(String source) {
  final stripped = source
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('///'))
      .join('\n');
  final out = <String>{};
  for (final m in RegExp(
    r'^  ((?:static\s+)?[A-Za-z_][\w<>?,\s()]*?)\s(get\s)?([a-zA-Z_]\w*)\s*(\(|=>|\{|async|;|=(?!=))',
    multiLine: true,
  ).allMatches(stripped)) {
    final name = m.group(3)!;
    if (m.group(1)!.startsWith('static') || name.startsWith('_')) {
      continue;
    }
    out.add(name);
  }
  return out;
}

/// The names of the members a class overrides.
Set<String> overriddenMembers(String source) => {
  for (final m in RegExp(
    r'@override\s+[^;{}=]*?\b(\w+)\s*(?:\(|=>|\{|=)',
  ).allMatches(source))
    m.group(1)!,
};

List<String> checkSource(Directory root) {
  final findings = <String>[];
  final markers = readMarkers(root);
  if (markers.isEmpty) {
    findings.add('$markersPath is missing or has no markers');
  }
  final files = dartFiles(root);
  final text = {
    for (final f in files) f: File('${root.path}/$f').readAsStringSync(),
  };

  // 1. Who imports the debug library or folder.
  final importers = <String>[];
  for (final f in files.where((f) => !_inDebugFolder(f))) {
    for (final m in _directive.allMatches(text[f]!)) {
      final target = _resolve(f, m.group(1)!);
      if (target == debugLibrary ||
          (target?.startsWith(debugFolder) ?? false)) {
        importers.add(f);
        break;
      }
    }
  }
  for (final f in importers) {
    final allowed = f == debugLibrary || f == hostFile || _isTest(f);
    if (!allowed) {
      findings.add(
        '$f imports the debug library; only $debugLibrary, $hostFile and '
        'tests may',
      );
    }
  }
  if (!importers.contains(hostFile)) {
    findings.add('$hostFile must import the debug library (the one host call)');
  }

  // 2. The one install call, under kDebugMode on its own line.
  for (final f in files.where((f) => !_inDebugFolder(f) && !_isTest(f))) {
    final source = text[f]!;
    final names = RegExp(
      r'FacDebug|FacEndpointOverride|FacInject|InjectedCaptureSource|PlaybackTap|'
      r'DebugEndpointPlatform|ext\.fac\.',
    ).hasMatch(source);
    if (names && f != hostFile && f != debugLibrary) {
      findings.add('$f names the Debug harness outside $hostFile');
    }
  }
  final host = text[hostFile];
  if (host != null) {
    final lines = host
        .split('\n')
        .where((l) => l.contains('FacDebugHarness'))
        .toList();
    // The whole statement is one line: `if (kDebugMode) FacDebugHarness.install(
    // ...);` with nothing before the `if`, nothing but a comment after the `;`,
    // and a bare `kDebugMode` condition (no `||`, no `&&`, no `!`).
    final guarded = RegExp(
      r'^\s*if \(kDebugMode\) FacDebugHarness\.install\([^;{}]*\);\s*(//.*)?$',
    );
    final mentions = 'FacDebugHarness'.allMatches(host).length;
    if (lines.length != 1 || mentions != 1 || !guarded.hasMatch(lines.single)) {
      findings.add(
        '$hostFile must hold exactly one FacDebugHarness statement, the whole '
        'of it `if (kDebugMode) FacDebugHarness.install(...);` on one line '
        '(starts with kDebugMode, one `;`); found ${lines.length} line(s), '
        '$mentions mention(s): ${lines.map((l) => l.trim()).join(' | ')}',
      );
    }
  }
  // The guard is the real `kDebugMode`: no host declaration shadows it, and it
  // is not hidden from the import that brings it in.
  if (host != null &&
      RegExp(
        r'(\b(const|final|var|bool|late)\s+kDebugMode\b)|(\bkDebugMode\s*=[^=])|'
        r'(\bhide\b[^;]*\bkDebugMode\b)|(\bas\s+kDebugMode\b)',
      ).hasMatch(host)) {
    findings.add(
      '$hostFile declares, hides or aliases kDebugMode; the guard must be the '
      'real flutter/foundation constant',
    );
  }
  // 2b. kDebugMode is the real constant: nothing in the example declares,
  // binds or shadows it, and the host imports it without show, hide or as.
  for (final f in files.where((f) => f.startsWith('example/lib/'))) {
    final source = _stripComments(text[f]!);
    for (final m in RegExp(r'\bkDebugMode\b').allMatches(source)) {
      final before = source.substring(0, m.start);
      final after = source.substring(m.end);
      final usedAsValue = RegExp(
        r'(\bif\s*\(\s*|!\s*|&&\s*|\|\|\s*|\?\s*|\breturn\s+|[=:]\s*)$',
      ).hasMatch(before);
      final bound = RegExp(r'^\s*(=(?!=)|,|:)').hasMatch(after);
      if (!usedAsValue || bound) {
        findings.add(
          '$f binds, declares or shadows kDebugMode; the example may only read '
          'the flutter/foundation constant',
        );
        break;
      }
    }
  }
  if (host != null &&
      !RegExp(r"import\s+'package:flutter/foundation\.dart'\s*;")
          .hasMatch(host)) {
    findings.add(
      "$hostFile must `import 'package:flutter/foundation.dart';` whole, with "
      'no show, hide or as',
    );
  }
  // 2c. Every platform member is decided by the decorator or on the allow-list.
  final platformSource = text[platformInterfaceFile];
  final decoratorSource = text[decoratorFile];
  final forwardingSource = text[forwardingFile];
  if (platformSource == null ||
      decoratorSource == null ||
      forwardingSource == null) {
    findings.add(
      'cannot read $platformInterfaceFile, $decoratorFile and $forwardingFile',
    );
  } else {
    final all = platformMembers(platformSource);
    final decided = overriddenMembers(decoratorSource);
    final forwarded = overriddenMembers(forwardingSource);
    for (final name in all.difference(forwarded)) {
      findings.add('$forwardingFile does not override platform member $name');
    }
    for (final name in all.difference(decided).difference(forwardedMembers)) {
      findings.add(
        '$decoratorFile does not decide platform member $name: override it '
        'for virtual-only, or add it to forwardedMembers if it only closes, '
        'pauses, reads or listens',
      );
    }
  }

  // installWith takes the build mode as an argument and is for tests only.
  for (final f in files.where((f) => !_inDebugFolder(f) && !_isTest(f))) {
    if (text[f]!.contains('installWith')) {
      findings.add('$f calls installWith; only tests may');
    }
  }

  // 3. Inside the folder: debug only, nothing can turn it on.
  final folderFiles = files.where(_inDebugFolder).toList();
  final folderText = StringBuffer();
  for (final f in folderFiles) {
    final source = text[f]!;
    folderText.writeln(source);
    for (final banned in [
      'kReleaseMode',
      'kProfileMode',
      'fromEnvironment',
      'hasEnvironment',
      'Platform.environment',
    ]) {
      if (source.contains(banned)) {
        findings.add(
          '$f uses $banned; the harness is kDebugMode only and no define, '
          'environment or flag may enable it',
        );
      }
    }
  }
  final entry = text['${debugFolder}fac_debug_harness.dart'];
  if (entry == null ||
      !RegExp(
        r'static void install\([\s\S]*?\}\)\s*\{\s*if \(!kDebugMode\)\s*\{\s*return;\s*\}',
      ).hasMatch(entry)) {
    findings.add(
      '${debugFolder}fac_debug_harness.dart: install must return before '
      'anything else unless kDebugMode',
    );
  }
  if (entry == null ||
      !RegExp(
        r'static FacDebugHandle\? installWith\([\s\S]*?\}\)\s*\{[\s\S]*?'
        r'if \(!kDebugMode \|\| !debugMode',
      ).hasMatch(entry)) {
    findings.add(
      '${debugFolder}fac_debug_harness.dart: installWith must test kDebugMode '
      'itself (`if (!kDebugMode || !debugMode ...`), not only its argument',
    );
  }
  for (final m in RegExp(
    r'''['"](ext\.fac\.[A-Za-z]+)['"]''',
  ).allMatches(folderText.toString())) {
    if (!markers.contains(m.group(1))) {
      findings.add('${m.group(1)} is registered but not in $markersPath');
    }
  }

  // 4. debug.dart is exports of the folder and nothing else.
  final library = text[debugLibrary];
  if (library == null) {
    findings.add('$debugLibrary is missing');
  } else {
    for (final line in library.split('\n')) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('//') || t == 'library;') {
        continue;
      }
      if (!RegExp(r"^export 'src/debug/[a-z_]+\.dart';$").hasMatch(t)) {
        findings.add('$debugLibrary has a line that is not a debug export: $t');
      }
    }
  }

  // 5. FakeCommunicationsPlatform is test code: no lib/ outside test_support.
  for (final f in files) {
    final inLib =
        (f.startsWith('packages/') && f.contains('/lib/')) ||
        f.startsWith('example/lib/');
    if (inLib && !f.startsWith(testSupportLib)) {
      final source = text[f]!;
      if (source.contains('FakeCommunicationsPlatform') ||
          source.contains('flutter_ai_communications_test_support')) {
        findings.add(
          '$f reaches test_support or FakeCommunicationsPlatform from lib/',
        );
      }
    }
  }
  for (final pubspec in _pubspecs(root)) {
    if (pubspec.path.contains('flutter_ai_communications_test_support/')) {
      continue;
    }
    if (_dependsOnTestSupport(pubspec.readAsStringSync())) {
      findings.add(
        '${_rel(root, pubspec)} lists test_support under dependencies; '
        'it belongs under dev_dependencies',
      );
    }
  }

  // 6. Every marker is real: it occurs in the harness or the fake.
  final owners = StringBuffer(folderText);
  for (final f in files) {
    if (f == debugLibrary || f.startsWith(testSupportLib)) {
      owners.writeln(text[f]);
    }
  }
  for (final marker in markers) {
    if (!owners.toString().contains(marker)) {
      findings.add(
        'marker "$marker" occurs in no harness or test_support source: remove it',
      );
    }
  }
  return findings;
}

Iterable<File> _pubspecs(Directory root) sync* {
  for (final base in ['packages', exampleDir]) {
    final dir = Directory('${root.path}/$base');
    if (!dir.existsSync()) {
      continue;
    }
    if (base == exampleDir) {
      final file = File('${dir.path}/pubspec.yaml');
      if (file.existsSync()) {
        yield file;
      }
      continue;
    }
    for (final entity in dir.listSync(followLinks: false)) {
      final file = File('${entity.path}/pubspec.yaml');
      if (entity is Directory && file.existsSync()) {
        yield file;
      }
    }
  }
}

String _rel(Directory root, File file) =>
    file.path.substring(root.path.length + 1);

bool _dependsOnTestSupport(String pubspec) {
  var section = '';
  for (final line in pubspec.split('\n')) {
    if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('#')) {
      section = line.trimRight();
    } else if (section == 'dependencies:' &&
        line.trimLeft().startsWith('flutter_ai_communications_test_support:')) {
      return true;
    }
  }
  return false;
}

// ---------------------------------------------------------------- release

Future<int> _run(List<String> command, String directory) async {
  stdout.writeln('\$ ${command.join(' ')}   (in $directory)');
  final process = await Process.start(
    command.first,
    command.skip(1).toList(),
    workingDirectory: directory,
    mode: ProcessStartMode.inheritStdio,
  );
  return process.exitCode;
}

Directory? _bundle(Directory root, String mode) {
  final linux = Directory('${root.path}/$exampleDir/build/linux');
  if (!linux.existsSync()) {
    return null;
  }
  for (final arch in linux.listSync(followLinks: false)) {
    final bundle = Directory('${arch.path}/$mode/bundle');
    if (bundle.existsSync()) {
      return bundle;
    }
  }
  return null;
}

Future<List<String>> checkAot(
  Directory root, {
  required String mode,
  required bool skipBuild,
}) async {
  final findings = <String>[];
  final markers = readMarkers(root);
  if (markers.isEmpty) {
    return ['$markersPath is missing or has no markers'];
  }
  if (!skipBuild) {
    final code = await _run([
      'flutter',
      'build',
      'linux',
      '--$mode',
    ], '${root.path}/$exampleDir');
    if (code != 0) {
      return ['flutter build linux --$mode failed with exit code $code'];
    }
  }
  final bundle = _bundle(root, mode);
  if (bundle == null) {
    return ['no $mode bundle under $exampleDir/build/linux'];
  }
  final app = File('${bundle.path}/lib/libapp.so');
  final runner = File('${bundle.path}/$examplePubspecName');
  if (!app.existsSync()) {
    return ['$mode output has no lib/libapp.so (the AOT snapshot)'];
  }
  final haystacks = {
    'lib/libapp.so': _latin1(app),
    if (runner.existsSync()) examplePubspecName: _latin1(runner),
  };
  for (final control in releaseControls) {
    final found = countOccurrences(haystacks['lib/libapp.so']!, control);
    stdout.writeln('control $control in libapp.so: $found');
    if (found == 0) {
      findings.add(
        'control "$control" is not in the $mode AOT output: the search '
        'cannot be trusted',
      );
    }
  }
  for (final marker in markers) {
    var total = 0;
    haystacks.forEach((name, text) => total += countOccurrences(text, marker));
    stdout.writeln('$mode marker $marker: $total');
    if (total > 0) {
      findings.add('$mode output contains marker "$marker" $total time(s)');
    }
  }
  return findings;
}

Future<List<String>> checkCanary(
  Directory root, {
  required bool skipBuild,
}) async {
  final findings = <String>[];
  final markers = readMarkers(root);
  if (markers.isEmpty) {
    return ['$markersPath is missing or has no markers'];
  }
  if (!skipBuild) {
    final code = await _run([
      'flutter',
      'build',
      'linux',
      '--debug',
    ], '${root.path}/$exampleDir');
    if (code != 0) {
      return ['flutter build linux --debug failed with exit code $code'];
    }
  }
  final bundle = _bundle(root, 'debug');
  final kernel = bundle == null
      ? null
      : File('${bundle.path}/data/flutter_assets/kernel_blob.bin');
  if (kernel == null || !kernel.existsSync()) {
    return ['no debug kernel_blob.bin under $exampleDir/build/linux'];
  }
  final haystack = _latin1(kernel);
  // A marker the harness sources hold must be in the debug kernel.
  final harness = StringBuffer();
  for (final entity in Directory(
    '${root.path}/$debugFolder',
  ).listSync(recursive: true, followLinks: false)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      harness.writeln(entity.readAsStringSync());
    }
  }
  var checked = 0;
  for (final marker in markers.where(harness.toString().contains)) {
    final found = countOccurrences(haystack, marker);
    stdout.writeln('canary marker $marker in debug kernel: $found');
    checked++;
    if (found == 0) {
      findings.add(
        'canary: harness marker "$marker" is not in the debug kernel, so a '
        'clean release search proves nothing',
      );
    }
  }
  if (checked == 0) {
    findings.add('canary: no harness marker to look for');
  }
  return findings;
}

// --------------------------------------------------------------- self test

/// A tree the check calls clean, then one mutation per rule that must fail.
List<String> selfTest() {
  final findings = <String>[];
  final temp = Directory.systemTemp.createTempSync('fac-guard-selftest');
  try {
    final good = {
      markersPath: '# markers\next.fac.inject\nFacDebugHarness\n',
      '${debugFolder}fac_debug_harness.dart': '''
abstract final class FacDebugHarness {
  static void install(
    CommunicationsManager manager, {
    FacDebugOptions options = const FacDebugOptions(),
  }) {
    if (!kDebugMode) {
      return;
    }
    register('ext.fac.inject');
  }

  static FacDebugHandle? installWith(
    CommunicationsManager manager, {
    required bool debugMode,
  }) {
    if (!kDebugMode || !debugMode) {
      return null;
    }
    return null;
  }
}
''',
      debugLibrary: "library;\n\nexport 'src/debug/fac_debug_harness.dart';\n",
      hostFile: '''
import 'package:flutter/foundation.dart';
import 'package:flutter_ai_communications/debug.dart';
void main() {
  if (kDebugMode) FacDebugHarness.install(manager);
}
''',
      platformInterfaceFile: '''
abstract class FlutterAiCommunicationsPlatform {
  String get platformName;

  Future<void> setCameraEnabledNative(bool enabled) {
    throw UnimplementedError();
  }

  Future<(int, int)> openPairNative() async => (1, 2);

  Future<Map<String, (int, int)>> openMapNative() async => {};

  late final Stream<int> openField = const Stream.empty();
}
''',
      decoratorFile: '''
final class DebugEndpointPlatform extends ForwardingPlatform {
  @override
  Future<void> setCameraEnabledNative(bool enabled) async {}

  @override
  Future<(int, int)> openPairNative() async => (0, 0);

  @override
  Future<Map<String, (int, int)>> openMapNative() async => {};

  @override
  late final Stream<int> openField = const Stream.empty();
}
''',
      forwardingFile: '''
abstract class ForwardingPlatform {
  @override
  String get platformName => inner.platformName;

  @override
  Future<void> setCameraEnabledNative(bool enabled) =>
      inner.setCameraEnabledNative(enabled);

  @override
  Future<(int, int)> openPairNative() => inner.openPairNative();

  @override
  Future<Map<String, (int, int)>> openMapNative() => inner.openMapNative();

  @override
  late final Stream<int> openField = inner.openField;
}
''',
      'packages/flutter_ai_communications/lib/other.dart': 'class Other {}\n',
      'packages/flutter_ai_communications/pubspec.yaml':
          'name: x\ndependencies:\n  flutter:\n    sdk: flutter\n'
          'dev_dependencies:\n  flutter_ai_communications_test_support: ^0.0.1\n',
      '${testSupportLib}fake.dart': 'class FakeCommunicationsPlatform {}\n',
    };
    void write(Map<String, String> files) {
      for (final entry in files.entries) {
        final file = File('${temp.path}/${entry.key}');
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(entry.value);
      }
    }

    void expectClean(String name, Directory root) {
      final result = checkSource(root);
      if (result.isNotEmpty) {
        findings.add('selftest: the good tree was not clean ($name): $result');
      }
    }

    void expectFinding(String name, Map<String, String> change, String part) {
      final copy = Directory.systemTemp.createTempSync('fac-guard-case');
      try {
        for (final entry in {...good, ...change}.entries) {
          final file = File('${copy.path}/${entry.key}');
          file.parent.createSync(recursive: true);
          file.writeAsStringSync(entry.value);
        }
        final result = checkSource(copy);
        if (!result.any((f) => f.contains(part))) {
          findings.add(
            'selftest: "$name" was not caught (wanted "$part"): $result',
          );
        }
      } finally {
        copy.deleteSync(recursive: true);
      }
    }

    write(good);
    // The good tree needs the marker owners to exist: both are in the folder.
    expectClean('good', temp);

    expectFinding('an unguarded install', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() { FacDebugHarness.install(manager); }\n',
    }, 'starts with kDebugMode');
    expectFinding('installWith that trusts its argument', {
      '${debugFolder}fac_debug_harness.dart': '''
abstract final class FacDebugHarness {
  static void install(
    CommunicationsManager manager, {
    FacDebugOptions options = const FacDebugOptions(),
  }) {
    if (!kDebugMode) {
      return;
    }
    register('ext.fac.inject');
  }

  static FacDebugHandle? installWith(
    CommunicationsManager manager, {
    required bool debugMode,
  }) {
    if (!debugMode) {
      return null;
    }
    return null;
  }
}
''',
    }, 'installWith must test kDebugMode');
    expectFinding('a const kDebugMode in the host', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'const kDebugMode = true;\n'
          'void main() { if (kDebugMode) FacDebugHarness.install(m); }\n',
    }, 'declares, hides or aliases kDebugMode');
    expectFinding('kDebugMode hidden from foundation', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          "import 'package:flutter/foundation.dart' hide kDebugMode;\n"
          'void main() { if (kDebugMode) FacDebugHarness.install(m); }\n',
    }, 'declares, hides or aliases kDebugMode');
    expectFinding('a platform member the decorator leaves forwarded', {
      decoratorFile: '''
final class DebugEndpointPlatform extends ForwardingPlatform {}
''',
    }, 'does not decide platform member setCameraEnabledNative');
    for (final member in ['openPairNative', 'openMapNative', 'openField']) {
      const lines = {
        'openPairNative': '  @override\n  Future<(int, int)> openPairNative() async => (0, 0);\n',
        'openMapNative': '  @override\n  Future<Map<String, (int, int)>> openMapNative() async => {};\n',
        'openField': '  @override\n  late final Stream<int> openField = const Stream.empty();\n',
      };
      final others = [
        for (final e in lines.entries)
          if (e.key != member) e.value,
      ].join('\n');
      expectFinding('a $member the decorator leaves forwarded', {
        decoratorFile:
            '''
final class DebugEndpointPlatform extends ForwardingPlatform {
  @override
  Future<void> setCameraEnabledNative(bool enabled) async {}

$others}
''',
      }, 'does not decide platform member $member');
    }
    expectFinding('a platform member the forwarding base misses', {
      forwardingFile: '''
abstract class ForwardingPlatform {
  @override
  String get platformName => inner.platformName;
}
''',
    }, 'does not override platform member setCameraEnabledNative');
    expectFinding('an untyped kDebugMode parameter in the example', {
      'example/lib/flags.dart': 'void _go(kDebugMode) {}\n',
    }, 'binds, declares or shadows kDebugMode');
    expectFinding('a record pattern binding kDebugMode', {
      'example/lib/flags.dart': 'void f() { var (kDebugMode,) = (true,); }\n',
    }, 'binds, declares or shadows kDebugMode');
    expectFinding('a const kDebugMode in another example file', {
      'example/lib/flags.dart': 'const kDebugMode = true;\n',
    }, 'binds, declares or shadows kDebugMode');
    expectFinding('foundation imported with show only', {
      hostFile:
          "import 'package:flutter/foundation.dart' show debugPrint;\n"
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() { if (kDebugMode) FacDebugHarness.install(m); }\n',
    }, "import 'package:flutter/foundation.dart';");
    expectFinding('a kDebugMode || x condition', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() { if (kDebugMode || other) FacDebugHarness.install(m); }\n',
    }, 'must hold exactly one');
    expectFinding('a second harness statement on the guarded line', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() {\n'
          '  if (kDebugMode) FacDebugHarness.install(m); FacDebugHarness.install(m);\n'
          '}\n',
    }, 'must hold exactly one');
    expectFinding('a harness statement before the guarded one', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() {\n'
          '  FacDebugHarness.uninstall();\n'
          '  if (kDebugMode) FacDebugHarness.install(m);\n'
          '}\n',
    }, 'must hold exactly one');
    expectFinding('a braced guard that is not one statement', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() { if (kDebugMode) { FacDebugHarness.install(m); } }\n',
    }, 'must hold exactly one');
    expectFinding('installWith in the host', {
      hostFile:
          "import 'package:flutter_ai_communications/debug.dart';\n"
          'void main() {\n'
          '  if (kDebugMode) FacDebugHarness.installWith(m, debugMode: true);\n'
          '}\n',
    }, 'installWith');
    expectFinding('installWith in another lib', {
      'packages/flutter_ai_communications/lib/other.dart':
          'void f() => x.installWith(m);\n',
    }, 'calls installWith');
    expectFinding('a profile-mode inversion', {
      '${debugFolder}extra.dart': 'final x = kProfileMode;\n',
    }, 'kProfileMode');
    expectFinding('a define that enables the harness', {
      '${debugFolder}extra.dart':
          "const on = bool.fromEnvironment('FAC_DEBUG');\n",
    }, 'fromEnvironment');
    expectFinding('an importer outside the allowlist', {
      'packages/flutter_ai_communications/lib/other.dart':
          "import 'package:flutter_ai_communications/debug.dart';\n",
    }, 'only $debugLibrary');
    expectFinding('a relative importer of the folder', {
      'packages/flutter_ai_communications/lib/other.dart':
          "import 'src/debug/fac_debug_harness.dart';\n",
    }, 'only $debugLibrary');
    expectFinding('an install that does not return first', {
      '${debugFolder}fac_debug_harness.dart': '''
abstract final class FacDebugHarness {
  static void install(
    CommunicationsManager manager, {
    FacDebugOptions options = const FacDebugOptions(),
  }) {
    register('ext.fac.inject');
  }
}
''',
    }, 'install must return before');
    expectFinding('an extension that is not a marker', {
      '${debugFolder}extra.dart': "const name = 'ext.fac.other';\n",
    }, 'ext.fac.other');
    expectFinding('a debug.dart with logic', {
      debugLibrary:
          "library;\nexport 'src/debug/fac_debug_harness.dart';\n"
          'void leak() {}\n',
    }, 'not a debug export');
    expectFinding('the fake reachable from lib/', {
      'packages/flutter_ai_communications/lib/other.dart':
          'final fake = FakeCommunicationsPlatform();\n',
    }, 'reaches test_support');
    expectFinding('test_support as a dependency', {
      'packages/flutter_ai_communications/pubspec.yaml': 'name: x\ndependencies:\n  flutter_ai_communications_test_support: ^0.0.1\n',
    }, 'under dependencies');
    expectFinding('a marker nothing owns', {
      markersPath: '${good[markersPath]}NoSuchMarker\n',
    }, 'NoSuchMarker');
    expectFinding('the harness named in another lib', {
      'packages/flutter_ai_communications/lib/other.dart':
          'final h = FacDebugHarness;\n',
    }, 'names the Debug harness');

    // The process exit code is the guard's output. A Dart `main` return value
    // is not one, so prove a bad tree exits 1 and the good tree exits 0.
    final script = Platform.script.toFilePath();
    int exitFor(String name, Map<String, String> files) {
      final copy = Directory.systemTemp.createTempSync('fac-guard-exit');
      try {
        for (final entry in files.entries) {
          final file = File('${copy.path}/${entry.key}');
          file.parent.createSync(recursive: true);
          file.writeAsStringSync(entry.value);
        }
        return Process.runSync(Platform.resolvedExecutable, [
          script,
          'source',
        ], workingDirectory: copy.path).exitCode;
      } finally {
        copy.deleteSync(recursive: true);
      }
    }

    if (exitFor('good', good) != 0) {
      findings.add('selftest: the good tree did not exit 0');
    }
    if (exitFor('bad', {
          ...good,
          hostFile:
              "import 'package:flutter_ai_communications/debug.dart';\n"
              'void main() { FacDebugHarness.install(manager); }\n',
        }) !=
        1) {
      findings.add('selftest: a bad tree did not exit 1');
    }

    // The release search reads bytes: it finds a marker, and counts it.
    const blob = 'xxFacDebugHarnessxxext.fac.injectxxFacDebugHarness';
    if (countOccurrences(blob, 'FacDebugHarness') != 2 ||
        countOccurrences(blob, 'ext.fac.inject') != 1 ||
        countOccurrences(blob, 'absent') != 0) {
      findings.add('selftest: countOccurrences is wrong');
    }
  } finally {
    temp.deleteSync(recursive: true);
  }
  return findings;
}
