/// Which native Production video path an injected frame source feeds
/// (ADR-0035).
///
/// The seam is inert in release code: an adapter reports no kind, refuses to
/// start and takes no frame, unless it is a debug build of an adapter that
/// implements it. Only the Debug harness (a debug-only folder, never imported
/// by a release app) drives it.
enum InjectedVideoKind {
  /// The camera Production video path.
  camera,

  /// The screen-send Production video path.
  screen,
}
