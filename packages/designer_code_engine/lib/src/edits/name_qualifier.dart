import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/scope.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_dart.dart';

import '../project/project_info.dart';
import '../values/value_codec.dart';

/// Maps library *families* and private `src/` URIs to the public import a
/// developer would write.
///
/// Flutter 3.47+ moved Material/Cupertino out of the SDK into `material_ui`
/// and `cupertino_ui`; `package:flutter/material.dart` still works but is
/// deprecated. The resolver honors whatever the file already imports, then
/// what the project depends on.
class LibraryFamilyResolver {
  const LibraryFamilyResolver(this.project);

  final ProjectInfo project;

  static const String widgets = 'flutter:widgets';
  static const String material = 'flutter:material';
  static const String cupertino = 'flutter:cupertino';

  /// Concrete import URI for [importId] in a file that already imports
  /// [existingImports].
  String resolve(String importId, Iterable<String> existingImports) {
    final List<String> imports = existingImports.toList();
    switch (_family(importId)) {
      case widgets:
        for (final String candidate in <String>[
          'package:flutter/widgets.dart',
          'package:material_ui/material_ui.dart',
          'package:flutter/material.dart',
          'package:cupertino_ui/cupertino_ui.dart',
          'package:flutter/cupertino.dart',
        ]) {
          if (imports.contains(candidate)) return candidate;
        }
        return 'package:flutter/widgets.dart';
      case material:
        if (imports.contains('package:flutter/material.dart')) return 'package:flutter/material.dart';
        if (imports.contains('package:material_ui/material_ui.dart')) return 'package:material_ui/material_ui.dart';
        return project.dependsOn('material_ui') ? 'package:material_ui/material_ui.dart' : 'package:flutter/material.dart';
      case cupertino:
        if (imports.contains('package:flutter/cupertino.dart')) return 'package:flutter/cupertino.dart';
        if (imports.contains('package:cupertino_ui/cupertino_ui.dart')) return 'package:cupertino_ui/cupertino_ui.dart';
        return project.dependsOn('cupertino_ui') ? 'package:cupertino_ui/cupertino_ui.dart' : 'package:flutter/cupertino.dart';
    }
    return publicLibraryFor(importId);
  }

  /// Public form of [_family]: `flutter:material` for any Material library.
  static String familyOf(String importIdOrUri) => _family(importIdOrUri);

  /// Family of an id or URI (`package:flutter/src/rendering/flex.dart` ->
  /// widgets), or the id itself when it is not a Flutter family.
  static String _family(String importId) {
    if (importId == widgets || importId == material || importId == cupertino) return importId;
    if (importId == 'dart:ui' || importId.startsWith('package:flutter/src/') || importId == 'package:flutter/widgets.dart') {
      if (importId.startsWith('package:flutter/src/material/')) return material;
      if (importId.startsWith('package:flutter/src/cupertino/')) return cupertino;
      return widgets;
    }
    if (importId.startsWith('package:material_ui/') || importId == 'package:flutter/material.dart') return material;
    if (importId.startsWith('package:cupertino_ui/') || importId == 'package:flutter/cupertino.dart') return cupertino;
    return importId;
  }

  /// `package:foo/src/bar.dart` -> `package:foo/foo.dart` (public entry point).
  static String publicLibraryFor(String uri) {
    final RegExpMatch? match = RegExp(r'^package:([^/]+)/src/').firstMatch(uri);
    if (match == null) return uri;
    final String package = match.group(1)!;
    return 'package:$package/$package.dart';
  }

  /// Whether [element] belongs to the library family/package [importId].
  static bool belongsTo(Element element, String importId) {
    final String? library = element.library?.uri.toString();
    if (library == null) return false;
    final String family = _family(importId);
    final String elementFamily = _family(library);
    if (family == widgets) {
      // Material/Cupertino re-export widgets; any Flutter family satisfies it.
      return elementFamily == widgets || elementFamily == material || elementFamily == cupertino;
    }
    if (family == material || family == cupertino) return elementFamily == family;
    String packageOf(String uri) => RegExp(r'^package:([^/]+)/').firstMatch(uri)?.group(1) ?? uri;
    return packageOf(library) == packageOf(importId);
  }
}

/// [NameQualifier] for one file edit: reuses names already in scope, adds the
/// import otherwise, and imports with a prefix when the simple name is taken
/// by an unrelated declaration.
class FileNameQualifier implements NameQualifier {
  FileNameQualifier({required this.unit, required this.builder, required this.families});

  final ResolvedUnitResult unit;
  final DartFileEditBuilder builder;
  final LibraryFamilyResolver families;
  final Map<String, String> _cache = <String, String>{};

  late final List<String> _existingImports = <String>[
    for (final LibraryImport import in unit.libraryFragment.libraryImports)
      if (import.importedLibrary != null) import.importedLibrary!.uri.toString(),
  ];

  @override
  String qualify(String className, {required String importId}) {
    return _cache.putIfAbsent('$importId::$className', () {
      final ScopeLookupResult lookup = unit.libraryFragment.scope.lookup(className);
      final Element? existing = lookup.getter;
      if (existing != null && LibraryFamilyResolver.belongsTo(existing, importId)) return className;
      final String uri = families.resolve(importId, _existingImports);
      // Re-exported by the very library we would import (signals re-exports
      // signals_flutter, flutter_bloc re-exports provider…).
      if (existing != null && _exportedBy(uri, className, existing)) return className;
      if (existing == null) {
        final ImportLibraryElementResult result = builder.importLibraryElement(Uri.parse(uri));
        _existingImports.add(uri);
        return result.prefix == null ? className : '${result.prefix}.$className';
      }
      // Name conflict with a different declaration: import with a prefix.
      final String prefix = _prefixFor(uri);
      final ImportLibraryElementResult result = builder.importLibraryElement(Uri.parse(uri), prefix: prefix);
      return '${result.prefix ?? prefix}.$className';
    });
  }

  @override
  void require(String name, {required String importId}) {
    _cache.putIfAbsent('$importId::?$name', () {
      if (unit.libraryFragment.scope.lookup(name).getter != null) return name;
      final String uri = families.resolve(importId, _existingImports);
      if (!_existingImports.contains(uri)) {
        builder.importLibraryElement(Uri.parse(uri));
        _existingImports.add(uri);
      }
      return name;
    });
  }

  bool _exportedBy(String uri, String name, Element existing) {
    for (final LibraryImport import in unit.libraryFragment.libraryImports) {
      final LibraryElement? library = import.importedLibrary;
      if (library != null && library.uri.toString() == uri && library.exportNamespace.get2(name) == existing) return true;
    }
    return false;
  }

  String _prefixFor(String uri) {
    final String base = RegExp(r'^package:([^/]+)/').firstMatch(uri)?.group(1) ?? 'lib';
    final String candidate = base.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
    String prefix = candidate;
    int n = 2;
    while (unit.libraryFragment.scope.lookup(prefix).getter != null) {
      prefix = '$candidate$n';
      n++;
    }
    return prefix;
  }
}

/// Qualifies every class with a per-library prefix (no conflicts possible)
/// and records the imports to emit.
class PrefixingQualifier implements NameQualifier {
  PrefixingQualifier(this.families);

  final LibraryFamilyResolver families;

  /// Import URI -> prefix.
  final Map<String, String> imports = <String, String>{};

  @override
  String qualify(String className, {required String importId}) {
    final String uri = families.resolve(importId, const <String>[]);
    final String prefix = imports.putIfAbsent(uri, () => 'p${imports.length}');
    return '$prefix.$className';
  }

  @override
  void require(String name, {required String importId}) {
    // Extensions stay applicable through prefixed imports.
    final String uri = families.resolve(importId, const <String>[]);
    imports.putIfAbsent(uri, () => 'p${imports.length}');
  }
}
