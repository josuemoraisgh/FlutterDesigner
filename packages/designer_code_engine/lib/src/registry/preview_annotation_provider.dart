import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:path/path.dart' as p;

import '../analysis/analysis_workspace.dart';
import '../analysis/flutter_types.dart';
import '../project/project_info.dart';
import 'widget_definition.dart';

/// Component previews declared with Flutter's official `@Preview` annotation
/// (`package:flutter/widget_previews.dart`): top-level functions returning a
/// widget. They appear in the palette's "Previews" group and are rendered by
/// the running app through the generated palette previews (§34/§35/§76).
class PreviewAnnotationProvider implements WidgetProvider {
  PreviewAnnotationProvider({required this.workspace, required this.project});

  final AnalysisWorkspace workspace;
  final ProjectInfo project;

  static const String group = 'Previews';
  static const String _previewLibrary = 'package:flutter/src/widget_previews/widget_previews.dart';

  @override
  String get name => 'previews';

  @override
  Future<List<WidgetDefinition>> definitions() async {
    final Directory lib = Directory(p.join(project.root, 'lib'));
    if (!lib.existsSync()) return const <WidgetDefinition>[];
    final List<WidgetDefinition> result = <WidgetDefinition>[];
    final List<File> files = lib
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));
    for (final File file in files) {
      final SomeUnitElementResult unit = await workspace.query(file.path, (AnalysisSession s) => s.getUnitElement(file.path));
      if (unit is! UnitElementResult) continue;
      final String relative = p.relative(file.path, from: p.join(project.root, 'lib')).replaceAll(r'\', '/');
      final String importUri = 'package:${project.name}/$relative';
      for (final TopLevelFunctionFragment fragment in unit.fragment.functions) {
        final TopLevelFunctionElement function = fragment.element;
        final DartObject? annotation = previewAnnotation(function);
        if (annotation == null) continue;
        if (!FlutterTypes.isWidget(function.returnType)) continue;
        if (function.formalParameters.any((FormalParameterElement p) => p.isRequired)) continue;
        final String name = function.name!;
        result.add(
          WidgetDefinition(
            id: 'preview:$relative:$name',
            className: name,
            displayName: annotation.getField('name')?.toStringValue() ?? name,
            category: annotation.getField('group')?.toStringValue() ?? 'Default',
            group: group,
            source: WidgetSource.project,
            importId: importUri,
            template: '@{$name}()',
            icon: 'eye',
            description: 'Component preview (@Preview) from lib/$relative',
            declaringLibrary: importUri,
          ),
        );
      }
    }
    return result;
  }

  /// The `@Preview(...)` value on [element], if any.
  static DartObject? previewAnnotation(Element element) {
    for (final ElementAnnotation annotation in element.metadata.annotations) {
      final Element? target = annotation.element;
      final InterfaceElement? cls = target is ConstructorElement ? target.enclosingElement : null;
      if (cls != null && cls.name == 'Preview' && cls.library.uri.toString() == _previewLibrary) {
        return annotation.computeConstantValue();
      }
    }
    return null;
  }
}
