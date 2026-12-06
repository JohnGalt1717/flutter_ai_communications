/// The Debug harness (ADR-0035): an injected microphone and a silent output in
/// the Endpoint catalog, an injected camera and an injected screen in the
/// Camera and Screen source catalogs, a Playback tap, an Endpoint override, and
/// the `ext.fac.*` VM service extensions that drive them.
///
/// Import this library from one place, call
/// `if (kDebugMode) FacDebugHarness.install(manager);` on one line, and
/// nowhere else. It is not part of `flutter_ai_communications.dart`, and a
/// release build of an app that follows the rule contains none of it. CI
/// builds the example in release and fails on any marker in the output.
library;

export 'src/debug/debug_endpoints.dart';
export 'src/debug/fac_debug_harness.dart';
export 'src/debug/fac_debug_options.dart';
export 'src/debug/fac_endpoint_override.dart';
export 'src/debug/injected_capture_source.dart';
export 'src/debug/injected_video_source.dart';
export 'src/debug/playback_tap.dart';
