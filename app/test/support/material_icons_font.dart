import 'dart:io';

/// Absolute path to the MaterialIcons font that ships inside the Flutter SDK.
///
/// Visual tests need that face loaded so icon glyphs are real glyphs instead
/// of boxes. They used to hard-code a path from one developer machine, which
/// made every one of them throw (and every overflow assertion fail) on CI and
/// on any other checkout. Resolve it from the running SDK instead.
String materialIconsFontPath() {
  const tail = 'bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';

  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final path = '$root/$tail';
    if (File(path).existsSync()) return path;
  }

  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final path = '${dir.path}/$tail';
    if (File(path).existsSync()) return path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }

  throw StateError(
      'MaterialIcons font not found under the running Flutter SDK; '
      'set FLUTTER_ROOT to the SDK root.');
}
