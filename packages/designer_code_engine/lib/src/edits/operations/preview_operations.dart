import 'package:analyzer/dart/element/element.dart';

import '../../analysis/flutter_types.dart';
import '../../binding/project_symbols.dart';
import '../../components/component_config.dart';
import '../../components/preview_values.dart';
import '../../engine_exception.dart';
import '../../registry/analyzer_widget_discovery.dart';
import '../../registry/template_builder.dart';
import '../edit_operation.dart';
import '../../values/value_codec.dart' show NameQualifier;
import '../name_qualifier.dart';
import '../text_edit.dart';

/// A variation of an official `@Preview` (Flutter's Widget Preview renders
/// each one side by side).
class PreviewVariation {
  const PreviewVariation(this.id, this.label, this.arguments);

  final String id;
  final String label;

  /// Named arguments of `Preview(...)`, with `@{Type|import}` placeholders.
  final String arguments;

  static const List<PreviewVariation> all = <PreviewVariation>[
    PreviewVariation('light', 'light', 'brightness: @{Brightness|flutter:widgets}.light'),
    PreviewVariation('dark', 'dark', 'brightness: @{Brightness|flutter:widgets}.dark'),
    PreviewVariation('largeText', 'text 2×', 'textScaleFactor: 2.0'),
    PreviewVariation('phone', 'phone', 'size: @{Size|flutter:widgets}(390, 844)'),
    PreviewVariation('tablet', 'tablet', 'size: @{Size|flutter:widgets}(820, 1180)'),
  ];
}

/// `addPreview`: writes an official `@Preview` function for a widget class
/// of the file — one annotation per variation (light/dark, text scale,
/// phone/tablet) — built with the same design-time values as a Component
/// Session (yaml factories, project factories, generated values). The
/// official Widget Preview then shows the component in every variation.
///
/// Params: `className`, `variations?` (ids of [PreviewVariation.all],
/// default light + dark), `arguments?` (parameter → Dart expression),
/// `functionName?`.
class AddPreviewOperation extends EditOperation {
  const AddPreviewOperation();

  static const String _previewLibrary = 'package:flutter/widget_previews.dart';

  @override
  String get name => 'addPreview';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final String className = params.requireString('className');
    final LibraryElement library = context.unit.libraryElement;
    final ClassElement? element = library.getClass(className);
    if (element == null || element.isAbstract || !FlutterTypes.isWidgetElement(element)) {
      throw EngineException('notAComponent', '$className is not a concrete widget class of ${context.path}');
    }
    final ConstructorElement? constructor = AnalyzerWidgetDiscovery.preferredConstructor(element);
    if (constructor == null) throw EngineException('noConstructor', '$className has no public constructor');

    final List<String> ids = <String>[
      for (final Object? v in (params['variations'] as List<Object?>?) ?? const <Object?>['light', 'dark']) '$v',
    ];
    final List<PreviewVariation> variations = <PreviewVariation>[
      for (final String id in ids)
        PreviewVariation.all.where((PreviewVariation v) => v.id == id).firstOrNull ??
            (throw EngineException('invalidParams', 'Unknown variation $id (${PreviewVariation.all.map((PreviewVariation v) => v.id).join(', ')})')),
    ];
    if (variations.isEmpty) throw EngineException('invalidParams', 'At least one variation is needed');

    final project = context.families.project;
    final ComponentConfig config = ComponentConfig.load(project.root);
    final ProjectSymbols symbols = await ProjectSymbols.load(context.unit.session, project);
    final PreviewValues values = PreviewValues.standard(factories: config.factories, project: ProjectFactories.index(symbols.libraries));
    final Map<String, Object?> given = params['arguments'] is Map ? (params['arguments']! as Map).cast<String, Object?>() : const <String, Object?>{};
    final Instantiation built = values.instantiate(
      element,
      constructor,
      importId: library.uri.toString(),
      overrides: <String, String>{...?config.defaults[className], for (final MapEntry<String, Object?> e in given.entries) e.key: '${e.value}'},
    );
    if (built.missing.isNotEmpty) {
      throw EngineException('missingArguments', '$className needs design-time values for: ${built.missing.join(', ')}');
    }

    final Set<String> taken = <String>{
      for (final TopLevelFunctionElement f in library.topLevelFunctions) ?f.name,
      for (final TopLevelVariableElement v in library.topLevelVariables) ?v.name,
      for (final ClassElement c in library.classes) ?c.name,
    };
    String functionName = params.optionalString('functionName') ?? '${className[0].toLowerCase()}${className.substring(1)}Preview';
    if (params.optionalString('functionName') == null) {
      final String base = functionName;
      for (int i = 2; taken.contains(functionName); i++) {
        functionName = '$base$i';
      }
    } else if (taken.contains(functionName)) {
      throw EngineException('nameTaken', '${context.path} already declares $functionName');
    }

    final String libraryUri = library.uri.toString();
    final List<TextEdit> edits = await context.buildEdits((builder, NameQualifier names) {
      String render(String template) => TemplateRenderer.render(template, names, defaultImportId: libraryUri);
      final String preview = names.qualify('Preview', importId: _previewLibrary);
      final String annotations = <String>[
        for (final PreviewVariation v in variations)
          "@$preview(group: '$className', name: '$className · ${v.label}', ${render(v.arguments)})",
      ].join('\n');
      final String widget = names.qualify('Widget', importId: LibraryFamilyResolver.widgets);
      final String content = context.content;
      final String separator = content.endsWith('\n') ? '\n' : '\n\n';
      builder.addSimpleInsertion(content.length, '$separator$annotations\n$widget $functionName() => ${render(built.call)};\n');
    });
    return PlannedEdit(edits: edits, label: 'Add @Preview for $className (${variations.map((PreviewVariation v) => v.label).join(', ')})');
  }
}
