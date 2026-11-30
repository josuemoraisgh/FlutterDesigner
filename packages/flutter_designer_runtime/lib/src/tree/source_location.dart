import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';

/// Where a widget instance was constructed in Dart source.
///
/// Produced by the `track-widget-creation` kernel transform (on by default in
/// debug builds) and read through the public [developer.CreationLocation] API.
@immutable
class SourceLocation {
  const SourceLocation({required this.file, required this.line, required this.column});

  /// Absolute `file:` URI of the source file.
  final String file;

  /// 1-based line.
  final int line;

  /// 1-based column.
  final int column;

  /// Stable key used to group runtime instances created by the same source
  /// expression (e.g. every item produced by a `for` element).
  String get key => '$file:$line:$column';

  Map<String, Object?> toJson() => <String, Object?>{'file': file, 'line': line, 'column': column};

  static SourceLocation? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? file = json['file'];
    final Object? line = json['line'];
    final Object? column = json['column'];
    if (file is! String || line is! num || column is! num) return null;
    return SourceLocation(file: file, line: line.toInt(), column: column.toInt());
  }

  @override
  bool operator ==(Object other) =>
      other is SourceLocation &&
      SourceUris.normalize(other.file) == SourceUris.normalize(file) &&
      other.line == line &&
      other.column == column;

  @override
  int get hashCode => Object.hash(SourceUris.normalize(file), line, column);

  @override
  String toString() => key;
}

/// Reads creation locations of widgets.
///
/// An interface so the tree builder and hit tester do not depend on the
/// concrete tracking mechanism (Dependency Inversion); tests can substitute it.
abstract interface class SourceLocator {
  SourceLocation? locationOf(Widget widget);
}

/// [SourceLocator] backed by `dart:developer`'s [developer.CreationLocation].
class CreationLocationSourceLocator implements SourceLocator {
  const CreationLocationSourceLocator();

  @override
  SourceLocation? locationOf(Widget widget) {
    final developer.CreationLocation? location = developer.CreationLocation.of(widget);
    if (location == null) return null;
    return SourceLocation(file: location.file, line: location.line, column: location.column);
  }
}

/// Decides which source files belong to the user's project ("design nodes"
/// are widgets constructed in project files, like the Inspector summary tree).
class ProjectScope {
  ProjectScope([Iterable<String> roots = const <String>[]]) {
    setRoots(roots);
  }

  final List<String> _roots = <String>[];

  /// Directories excluded even when inside a root: generated/tool output and
  /// the designer's own chrome (never a design node, even when the runtime
  /// package is vendored inside the project).
  static const List<String> _excludedSegments = <String>[
    '/.dart_tool/',
    '/build/',
    '/.pub-cache/',
    '/flutter_designer_runtime/lib/',
  ];

  List<String> get roots => List<String>.unmodifiable(_roots);

  bool get hasRoots => _roots.isNotEmpty;

  /// Memo of raw file string -> membership. Creation-location file strings are
  /// compile-time constants, so the cache stays small and lookups are cheap
  /// even when walking thousands of elements per frame.
  final Map<String, bool> _memo = <String, bool>{};

  void setRoots(Iterable<String> roots) {
    _memo.clear();
    _roots
      ..clear()
      ..addAll(roots.map(SourceUris.normalizeDirectory).where((String r) => r.isNotEmpty));
  }

  bool contains(SourceLocation location) =>
      _memo.putIfAbsent(location.file, () => _computeContains(location.file));

  bool _computeContains(String rawFile) {
    final String file = SourceUris.normalize(rawFile);
    for (final String root in _roots) {
      if (!file.startsWith(root)) continue;
      final String relative = file.substring(root.length - 1);
      if (_excludedSegments.any(relative.contains)) return false;
      return true;
    }
    return false;
  }
}

/// URI normalization shared by every comparison of source paths.
abstract final class SourceUris {
  /// Converts a path or URI to a comparable `file:///` URI string.
  ///
  /// Windows drive letters and percent-encoding vary between producers (the
  /// kernel transform, VS Code, the analyzer), so comparisons must normalize.
  static String normalize(String pathOrUri) {
    String value = pathOrUri.trim();
    if (value.isEmpty) return value;
    if (!value.startsWith('file:')) {
      value = value.replaceAll(r'\', '/');
      value = value.startsWith('/') ? 'file://$value' : 'file:///$value';
    }
    try {
      value = Uri.decodeFull(value);
    } on ArgumentError {
      // Keep the raw value: it is still usable for prefix comparison.
    }
    value = value.replaceAll(r'\', '/');
    // file:///C:/x and file:///c:/x denote the same file on Windows.
    final RegExpMatch? drive = RegExp(r'^file:///([A-Za-z]):').firstMatch(value);
    if (drive != null) {
      value = 'file:///${drive.group(1)!.toLowerCase()}:${value.substring(drive.end)}';
    }
    return value;
  }

  static String normalizeDirectory(String pathOrUri) {
    final String value = normalize(pathOrUri);
    if (value.isEmpty) return value;
    return value.endsWith('/') ? value : '$value/';
  }
}
