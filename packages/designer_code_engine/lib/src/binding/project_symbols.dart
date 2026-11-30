import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:path/path.dart' as p;

import '../project/project_info.dart';

/// Classes and top-level variables declared by the project's `lib/`
/// (generated parts included: riverpod_generator providers live there).
///
/// Loaded from the *same* analysis session as the unit being edited, so
/// types compare correctly with the unit's type system. Never cached across
/// sessions: element identity is per session.
class ProjectSymbols {
  ProjectSymbols._(this.classes, this.variables, this.libraries);

  static Future<ProjectSymbols> load(AnalysisSession session, ProjectInfo project) async {
    final Directory lib = Directory(p.join(project.root, 'lib'));
    final List<InterfaceElement> classes = <InterfaceElement>[];
    final List<TopLevelVariableElement> variables = <TopLevelVariableElement>[];
    final Set<LibraryElement> seen = <LibraryElement>{};
    final List<LibraryElement> libraries = <LibraryElement>[];
    if (lib.existsSync()) {
      final List<String> files = <String>[
        for (final FileSystemEntity f in lib.listSync(recursive: true))
          if (f is File && f.path.endsWith('.dart')) p.normalize(f.path),
      ]..sort();
      for (final String file in files) {
        // Element model only (no AST resolution): cheap after the first call.
        final SomeUnitElementResult result = await session.getUnitElement(file);
        if (result is! UnitElementResult) continue;
        final LibraryElement library = result.fragment.element;
        if (!seen.add(library)) continue;
        libraries.add(library);
        classes.addAll(library.classes);
        variables.addAll(library.topLevelVariables);
      }
    }
    return ProjectSymbols._(
      List<InterfaceElement>.unmodifiable(classes),
      List<TopLevelVariableElement>.unmodifiable(variables),
      List<LibraryElement>.unmodifiable(libraries),
    );
  }

  final List<InterfaceElement> classes;
  final List<TopLevelVariableElement> variables;
  final List<LibraryElement> libraries;

  /// Public import for a project element (`package:app/state/cart.dart`).
  static String importOf(Element element) => element.library!.uri.toString();
}
