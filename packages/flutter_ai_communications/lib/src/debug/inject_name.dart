final _safeName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

final _reservedStem = RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$');

/// Whether [name] is a bare file name `ext.fac.inject` may open: a short
/// pattern of letters, digits, dot, dash and underscore, starting with a
/// letter or digit, no `..`, and not a Windows device name (`NUL.wav` opens
/// the null device there).
bool isSafeInjectName(String name) {
  if (!_safeName.hasMatch(name) || name.contains('..')) {
    return false;
  }
  final stem = name.split('.').first.toUpperCase();
  return !_reservedStem.hasMatch(stem);
}
