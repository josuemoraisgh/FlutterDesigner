import 'package:analyzer/dart/element/element.dart';

import '../analysis/flutter_types.dart';
import '../model/widget_describer.dart';
import 'template_builder.dart';
import 'widget_classifier.dart';
import 'widget_definition.dart';

/// Turns analyzer class elements into palette definitions. Shared by the
/// project and package providers (single responsibility: element ->
/// definition mapping).
abstract final class AnalyzerWidgetDiscovery {
  /// Whether [element] is a widget that can be instantiated from a palette.
  static bool isDesignable(InterfaceElement element) {
    final String? name = element.name;
    if (name == null || name.startsWith('_')) return false;
    if (element is! ClassElement || element.isAbstract) return false;
    if (!FlutterTypes.isWidgetElement(element)) return false;
    return preferredConstructor(element) != null;
  }

  /// The unnamed public constructor if present, else the first public one
  /// (factories included: they are callable the same way).
  static ConstructorElement? preferredConstructor(InterfaceElement element) {
    ConstructorElement? fallback;
    for (final ConstructorElement c in element.constructors) {
      if (!c.isPublic) continue;
      if (c.name == null || c.name == 'new' || c.name!.isEmpty) return c;
      fallback ??= c;
    }
    return fallback;
  }

  static WidgetDefinition toDefinition(
    InterfaceElement element, {
    required String id,
    required String category,
    required String group,
    required WidgetSource source,
    required String importId,
    String? package,
    bool returnsScaffold = false,
    SourcePosition? location,
  }) {
    final ConstructorElement constructor = preferredConstructor(element)!;
    final (String template, List<RequiredInput> inputs) = TemplateBuilder.build(element, constructor, importId: importId);
    final String? ctorName = constructor.name == null || constructor.name == 'new' ? null : constructor.name;
    return WidgetDefinition(
      id: id,
      className: element.name!,
      constructor: ctorName,
      displayName: ctorName == null ? element.name! : '${element.name}.$ctorName',
      category: category,
      group: group,
      source: source,
      importId: importId,
      package: package,
      template: template,
      constCapable: constructor.isConst && inputs.isEmpty && !template.contains('{}'),
      requiredInputs: inputs,
      description: Docs.summary(element.documentationComment, max: 200),
      declaringLibrary: element.library.uri.toString(),
      icon: 'symbol-class',
      kind: WidgetClassifier.classify(element, constructor, returnsScaffold: returnsScaffold),
      location: location,
      supertypes: WidgetClassifier.inheritance(element),
    );
  }
}
