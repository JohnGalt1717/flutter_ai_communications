// Guard for the Debug harness (ADR-0035): the injected capture source, the
// injected camera and screen sources, their `ext.fac.*` extensions and
// `FakeCommunicationsPlatform` must exist only in debug builds and tests, never
// in a release app. Every package's debug folder (`lib/src/debug/`) is covered,
// not only the core package's (ADR-0036 F22).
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

/// The core package's debug folder and entry: the one the host installs from.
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
  'injectedVideoKinds',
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
  'detachProductionVideoPathNative',
  'detachScreenProductionVideoPathNative',
  'lastNativeVideoFormat',
  'lastCameraFrameCount',
  'lastCameraLiveFrames',
  'endScreenPickNative',
  'screenPreviewReady',
  'stopScreenShareNative',
  'lastScreenNativeFormat',
  'lastScreenUnavailableReason',
};

/// Adapter files that carry the debug-build-only native entry of the injected
/// video seam (ADR-0035): each seam marker string in them must sit behind an
/// `if (!kDebugMode)` return, so a release or profile AOT build drops it and
/// the marker scan proves it.
const dartSeamFiles = [
  'packages/flutter_ai_communications_linux/lib/src/camera_channel.dart',
  'packages/flutter_ai_communications_linux/lib/src/screen_channel.dart',
];

/// Native files with the same entry. Every seam token in them must sit inside
/// an `#ifndef NDEBUG` region: Flutter's plugin build defines NDEBUG for the
/// profile and release configurations, so those builds do not contain it.
const nativeSeamFiles = [
  'packages/flutter_ai_communications_linux/linux/camera_graph.h',
  'packages/flutter_ai_communications_linux/linux/camera_graph.cc',
  'packages/flutter_ai_communications_linux/linux/screen_graph.h',
  'packages/flutter_ai_communications_linux/linux/screen_graph.cc',
  'packages/flutter_ai_communications_linux/linux/'
      'flutter_ai_communications_linux_plugin.cc',
];

/// A second package's debug folder and entry, for the guard's self test.
const linuxFolder = 'packages/flutter_ai_communications_linux/lib/src/debug';
const linuxLibrary = 'packages/flutter_ai_communications_linux/lib/debug.dart';

/// The channel names and tokens of the injected video seam.
const seamTokens = [
  'startInjectedCameraNative',
  'startInjectedScreenNative',
  'pushInjectedFrameNative',
];
const nativeSeamTokens = [
  ...seamTokens,
  'StartInjected',
  'PushInjected',
  'injected_',
];
const exampleDir = 'example';
const examplePubspecName = 'flutter_ai_communications_example';

/// Strings every release build holds, so a clean marker count is not a read
/// of an empty or stripped file. Each is a class the example links.
const releaseControls = ['CommunicationsManager', 'StartReady'];

/// The Linux plugin's own library holds the injected video entry only in a
/// debug build. It is searched with the same markers, with a control string
/// every build of it holds (its channel name).
const pluginLibrary = 'lib/libflutter_ai_communications_linux_plugin.so';
const pluginControl = 'flutter_ai_communications/methods';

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

final _debugFolderPattern = RegExp(r'^(packages/[A-Za-z0-9_]+)/lib/src/debug/');
final _debugLibraryPattern = RegExp(
  r'^(packages/[A-Za-z0-9_]+)/lib/debug\.dart$',
);
final _anyDebugDirPattern = RegExp(
  r'^(packages/[A-Za-z0-9_]+)/lib/(?:.*/)?debug/',
);

/// Whether [path] is in some package's debug folder (`lib/src/debug/`).
bool _inDebugFolder(String path) => _debugFolderPattern.hasMatch(path);

/// The package (`packages/<name>`) whose debug folder holds [path], or null.
String? _folderOwner(String path) =>
    _debugFolderPattern.firstMatch(path)?.group(1);

/// The package whose debug entry [path] is, or null.
String? _libraryOwner(String path) =>
    _debugLibraryPattern.firstMatch(path)?.group(1);

/// Whether [path] is some package's debug entry (`lib/debug.dart`).
bool _isDebugLibrary(String path) => _libraryOwner(path) != null;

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

  // 1. Who imports a debug library or folder: only the example (the host), a
  // test, and a package's own debug entry for its own folder.
  final importers = <String>[];
  for (final f in files) {
    final inFolder = _inDebugFolder(f);
    for (final m in _directive.allMatches(text[f]!)) {
      final target = _resolve(f, m.group(1)!);
      if (target == null ||
          !(_isDebugLibrary(target) || _inDebugFolder(target))) {
        continue;
      }
      final owner = _libraryOwner(target) ?? _folderOwner(target);
      if (inFolder) {
        // A debug folder reaches its own folder and nothing else of the kind.
        if (_folderOwner(f) != owner || _isDebugLibrary(target)) {
          findings.add(
            '$f imports the debug code of another package or its entry; a '
            'debug folder may import only its own folder',
          );
        }
        continue;
      }
      importers.add(f);
      final allowed =
          f == hostFile ||
          _isTest(f) ||
          (_libraryOwner(f) == owner && _inDebugFolder(target));
      if (!allowed) {
        findings.add(
          '$f imports the debug library; only $debugLibrary (and a package\'s '
          'own debug entry, for its own folder), $hostFile and tests may',
        );
      }
      break;
    }
  }
  if (!importers.contains(hostFile)) {
    findings.add('$hostFile must import the debug library (the one host call)');
  }
  // One debug folder per package, in the one place, with its own entry.
  final folderOwners = {for (final f in files) ?_folderOwner(f)};
  for (final f in files) {
    if (_anyDebugDirPattern.hasMatch(f) && !_inDebugFolder(f)) {
      findings.add(
        '$f is in a debug folder that is not the package\'s one debug '
        'folder lib/src/debug/',
      );
    }
  }
  for (final owner in folderOwners) {
    if (!text.containsKey('$owner/lib/debug.dart')) {
      findings.add(
        '$owner has a debug folder but no lib/debug.dart: a debug folder is '
        'exported only from its own package\'s debug entry',
      );
    }
  }

  // 2. The one install call, under kDebugMode on its own line.
  for (final f in files.where((f) => !_inDebugFolder(f) && !_isTest(f))) {
    final source = text[f]!;
    final names = RegExp(
      r'FacDebug|FacEndpointOverride|FacInject|FacVideo|InjectedCaptureSource|'
      r'InjectedVideoSource|PlaybackTap|DebugEndpointPlatform|ext\.fac\.',
    ).hasMatch(source);
    if (names && f != hostFile && !_isDebugLibrary(f)) {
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

  // 4. Every debug.dart is exports of its package's folder and nothing else.
  if (text[debugLibrary] == null) {
    findings.add('$debugLibrary is missing');
  }
  for (final f in files.where(_isDebugLibrary)) {
    for (final line in text[f]!.split('\n')) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('//') || t == 'library;') {
        continue;
      }
      if (!RegExp(r"^export 'src/debug/[a-z_]+\.dart';$").hasMatch(t)) {
        findings.add('$f has a line that is not a debug export: $t');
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
    if (_isDebugLibrary(f) ||
        f.startsWith(testSupportLib) ||
        dartSeamFiles.contains(f)) {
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

  // 7. The injected video seam in the adapters is debug-build only: Dart
  // behind `if (!kDebugMode)`, native behind `#ifndef NDEBUG`.
  for (final f in dartSeamFiles) {
    final source = text[f];
    if (source == null) {
      findings.add('cannot read seam file $f');
      continue;
    }
    for (final token in seamTokens) {
      if (!markers.contains(token)) {
        findings.add('seam string "$token" is not in $markersPath');
      }
      var from = 0;
      while (true) {
        final at = source.indexOf(token, from);
        if (at < 0) {
          break;
        }
        from = at + token.length;
        // The guard must be in the same member as the token, not in a
        // neighbour: the member starts at the last 2-space-indented line before
        // the token that ends in `{` or holds `=>` (an expression body), and the
        // guard must stand at that member's top level (4 spaces, as `dart
        // format` lays out a class member), not inside a closure or a block.
        var memberStart = 0;
        for (final m in _memberStart.allMatches(source.substring(0, at))) {
          memberStart = m.start;
        }
        final body = source.substring(memberStart, at);
        if (!_topLevelGuard.hasMatch(body)) {
          findings.add(
            '$f uses "$token" with no `if (!kDebugMode)` return earlier in the '
            'same member: a release build would carry the injected video entry',
          );
        }
      }
    }
  }
  for (final f in nativeSeamFiles) {
    final path = File('${root.path}/$f');
    if (!path.existsSync()) {
      findings.add('cannot read native seam file $f');
      continue;
    }
    findings.addAll(_checkNdebugRegions(f, path.readAsStringSync()));
  }
  return findings;
}

/// Members of one class, indented as the real adapter files are.
String _seamClass(String members) =>
    'class C {\n${members.trimRight().split('\n').map((l) => l.isEmpty ? l : '  $l').join('\n')}\n}\n';

/// The first line of a class member: a 2-space-indented line that opens a block
/// (`{`) or holds the `=>` of an expression body (also a `) =>` that closes a
/// multi-line parameter list). A comment line is never one.
final _memberStart = RegExp(r'^  (?!//)\S.*(\{\s*$|=>)', multiLine: true);

/// `if (!kDebugMode) { return` at a member's top level (4 spaces).
final _topLevelGuard = RegExp(
  r'^    if \(!kDebugMode\) \{\s*return',
  multiLine: true,
);

/// Every seam token in [source] must be on a line inside an `#ifndef NDEBUG`
/// region (the `#else` side of one does not count).
List<String> _checkNdebugRegions(String name, String source) {
  final findings = <String>[];
  final stack = <bool>[];
  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final t = line.trim();
    if (t.startsWith('#if')) {
      stack.add(RegExp(r'^#ifndef\s+NDEBUG\b').hasMatch(t));
    } else if (t.startsWith('#else') || t.startsWith('#elif')) {
      if (stack.isNotEmpty) {
        stack[stack.length - 1] = false;
      }
    } else if (t.startsWith('#endif')) {
      if (stack.isNotEmpty) {
        stack.removeLast();
      }
    } else {
      for (final token in nativeSeamTokens) {
        if (line.contains(token) && !stack.contains(true)) {
          findings.add(
            '$name:${i + 1} uses "$token" outside `#ifndef NDEBUG`: a profile '
            'or release build of the plugin would carry the injected video '
            'entry',
          );
        }
      }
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
  final plugin = File('${bundle.path}/$pluginLibrary');
  if (!plugin.existsSync()) {
    return [
      '$mode output has no $pluginLibrary (the native seam cannot be '
          'searched)',
    ];
  }
  final haystacks = {
    'lib/libapp.so': _latin1(app),
    if (runner.existsSync()) examplePubspecName: _latin1(runner),
    pluginLibrary: _latin1(plugin),
  };
  final pluginControlCount = countOccurrences(
    haystacks[pluginLibrary]!,
    pluginControl,
  );
  stdout.writeln(
    'control $pluginControl in $pluginLibrary: $pluginControlCount',
  );
  if (pluginControlCount == 0) {
    findings.add(
      'control "$pluginControl" is not in the $mode plugin library: the '
      'native search cannot be trusted',
    );
  }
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
  for (final f in dartFiles(root).where(_inDebugFolder)) {
    harness.writeln(File('${root.path}/$f').readAsStringSync());
  }
  // The adapters' injected entry is Dart too: the debug kernel must hold it.
  for (final f in dartSeamFiles) {
    final file = File('${root.path}/$f');
    if (file.existsSync()) {
      harness.writeln(file.readAsStringSync());
    }
  }
  // The debug plugin must hold the native entry the release plugin lacks.
  final plugin = File('${bundle!.path}/$pluginLibrary');
  if (!plugin.existsSync()) {
    findings.add('canary: no $pluginLibrary in the debug bundle');
  } else {
    final text = _latin1(plugin);
    for (final token in seamTokens) {
      final found = countOccurrences(text, token);
      stdout.writeln('canary seam $token in debug plugin: $found');
      if (found == 0) {
        findings.add(
          'canary: "$token" is not in the debug plugin library, so a clean '
          'release plugin search proves nothing',
        );
      }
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
      markersPath:
          '# markers\next.fac.inject\nFacDebugHarness\nLinuxDebugThing\n'
          '${seamTokens.join('\n')}\n',
      // A second package's debug folder and entry (ADR-0036 F22).
      '$linuxFolder/thing.dart': 'class LinuxDebugThing {}\n',
      linuxLibrary: "library;\n\nexport 'src/debug/thing.dart';\n",
      // The seam in the adapter: Dart behind kDebugMode, native behind NDEBUG.
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  if (!kDebugMode) {
    return;
  }
  await m.invokeMethod('startInjectedCameraNative');
  await m.invokeMethod('pushInjectedFrameNative');
}
'''),
      dartSeamFiles[1]: _seamClass('''
Future<void> b() async {
  if (!kDebugMode) {
    return;
  }
  await m.invokeMethod('startInjectedScreenNative');
}
'''),
      nativeSeamFiles[0]: '#ifndef NDEBUG\n  bool StartInjected();\n  bool injected_;\n#endif\n',
      nativeSeamFiles[1]: '#ifndef NDEBUG\nbool G::StartInjected() { return injected_; }\n#endif\n',
      nativeSeamFiles[2]: '#ifndef NDEBUG\n  bool PushInjected();\n#endif\n',
      nativeSeamFiles[3]: '#ifndef NDEBUG\nbool S::PushInjected() { return injected_; }\n#endif\nint other;\n',
      nativeSeamFiles[4]: '''
#ifndef NDEBUG
  } else if (strcmp(method, "startInjectedCameraNative") == 0) {
  } else if (strcmp(method, "startInjectedScreenNative") == 0) {
  } else if (strcmp(method, "pushInjectedFrameNative") == 0) {
#endif
''',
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

    void expectFinding(
      String name,
      Map<String, String> change,
      String part, {
      List<String> remove = const [],
    }) {
      final copy = Directory.systemTemp.createTempSync('fac-guard-case');
      try {
        final tree = {...good, ...change}
          ..removeWhere((k, _) => remove.contains(k));
        for (final entry in tree.entries) {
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

    // F22: the check covers every package's debug folder, not the core's only.
    expectFinding('a banned define in a second package folder', {
      '$linuxFolder/extra.dart':
          "const on = bool.fromEnvironment('FAC_DEBUG');\n",
    }, 'fromEnvironment');
    expectFinding('a profile-mode inversion in a second package folder', {
      '$linuxFolder/extra.dart': 'final x = kReleaseMode;\n',
    }, 'kReleaseMode');
    expectFinding('an extension in a second package folder that is no marker', {
      '$linuxFolder/extra.dart': "const name = 'ext.fac.linuxOther';\n",
    }, 'ext.fac.linuxOther');
    expectFinding(
      'a second package folder with no debug entry',
      {},
      'has a debug folder but no lib/debug.dart',
      remove: [linuxLibrary],
    );
    expectFinding('a second package entry with logic', {
      linuxLibrary:
          "library;\nexport 'src/debug/thing.dart';\nvoid leak() {}\n",
    }, 'not a debug export');
    expectFinding('a release file of a second package importing its folder', {
      'packages/flutter_ai_communications_linux/lib/other.dart':
          "import 'src/debug/thing.dart';\n",
    }, 'imports the debug library');
    expectFinding('a release file importing a second package entry', {
      'packages/flutter_ai_communications/lib/other.dart':
          "import 'package:flutter_ai_communications_linux/debug.dart';\n",
    }, 'imports the debug library');
    expectFinding('one package entry exporting another package folder', {
      linuxLibrary: "library;\nexport 'package:flutter_ai_communications/src/debug/fac_debug_harness.dart';\n",
    }, 'not a debug export');
    expectFinding('a second package entry importing the core folder', {
      linuxLibrary:
          "library;\nimport 'package:flutter_ai_communications/debug.dart';\n",
    }, 'imports the debug library');
    expectFinding('a folder importing another package\'s entry', {
      '$linuxFolder/extra.dart':
          "import 'package:flutter_ai_communications/debug.dart';\n",
    }, 'imports the debug code of another package');
    expectFinding('a debug folder in the wrong place', {
      'packages/flutter_ai_communications_linux/lib/ui/debug/panel.dart':
          'class Panel {}\n',
    }, 'not the package\'s one debug folder');
    expectFinding('the harness named in a second package release file', {
      'packages/flutter_ai_communications_linux/lib/other.dart':
          'final h = InjectedVideoSource;\n',
    }, 'names the Debug harness');
    expectFinding('a marker owned by nothing in a second package', {
      markersPath: '${good[markersPath]}NoSuchLinuxMarker\n',
    }, 'NoSuchLinuxMarker');
    // The injected video seam in the adapters.
    expectFinding('an injected channel name with no kDebugMode return', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  await m.invokeMethod('startInjectedCameraNative');
  await m.invokeMethod('pushInjectedFrameNative');
}
'''),
    }, 'no `if (!kDebugMode)` return');
    expectFinding('a guard in one member and the token in the next', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  if (!kDebugMode) {
    return;
  }
  await m.invokeMethod('startInjectedCameraNative');
}

Future<bool> b() async {
  return m.invokeMethod('pushInjectedFrameNative');
}
'''),
    }, 'no `if (!kDebugMode)` return earlier in the same member');
    expectFinding('an expression-bodied member after a guarded one (#195)', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  if (!kDebugMode) {
    return;
  }
  await m.invokeMethod('startInjectedCameraNative');
}

Future<bool> b() => m.invokeMethod('pushInjectedFrameNative');
'''),
    }, 'no `if (!kDebugMode)` return earlier in the same member');
    expectFinding('a multi-line expression-bodied member (#195)', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  if (!kDebugMode) {
    return;
  }
  await m.invokeMethod('startInjectedCameraNative');
}

Future<bool> b(
  int x,
) => m.invokeMethod('pushInjectedFrameNative');
'''),
    }, 'no `if (!kDebugMode)` return earlier in the same member');
    expectFinding('a guard inside a nested closure (#195)', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  await run(() async {
    if (!kDebugMode) {
      return;
    }
  });
  await m.invokeMethod('startInjectedCameraNative');
  await m.invokeMethod('pushInjectedFrameNative');
}
'''),
    }, 'no `if (!kDebugMode)` return earlier in the same member');
    expectFinding('a guard in a block that closed before the token (#195)', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  if (ready) {
    if (!kDebugMode) {
      return;
    }
  }
  await m.invokeMethod('startInjectedCameraNative');
  await m.invokeMethod('pushInjectedFrameNative');
}
'''),
    }, 'no `if (!kDebugMode)` return earlier in the same member');
    expectFinding('a guard that does not return', {
      dartSeamFiles[0]: _seamClass('''
Future<void> a() async {
  if (!kDebugMode) {
    log('x');
  }
  await m.invokeMethod('startInjectedCameraNative');
  await m.invokeMethod('pushInjectedFrameNative');
}
'''),
    }, 'no `if (!kDebugMode)` return earlier in the same member');
    expectFinding('an injected native token outside NDEBUG', {
      nativeSeamFiles[1]: 'bool G::StartInjected() { return injected_; }\n',
    }, 'outside `#ifndef NDEBUG`');
    expectFinding('an injected native token in the #else of NDEBUG', {
      nativeSeamFiles[1]: '#ifndef NDEBUG\n#else\nbool G::PushInjected() { return 1; }\n#endif\n',
    }, 'outside `#ifndef NDEBUG`');
    expectFinding('a seam channel name that is no marker', {
      markersPath:
          '# markers\next.fac.inject\nFacDebugHarness\nLinuxDebugThing\n',
    }, 'is not in $markersPath');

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
