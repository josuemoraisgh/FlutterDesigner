import '../engine_exception.dart';
import '../registry/template_builder.dart';
import '../registry/widget_definition.dart';
import '../values/value_codec.dart';
import 'edit_operation.dart';

/// A widget expression ready to be inserted.
class WidgetSnippet {
  const WidgetSnippet({required this.source, required this.constCapable, required this.label});

  /// Dart expression without a leading `const`.
  final String source;

  /// Whether `const` may be prefixed in a non-const context.
  final bool constCapable;
  final String label;

  /// Source with `const` added when allowed and useful.
  String render({required bool inConstContext}) =>
      constCapable && !inConstContext ? 'const $source' : source;
}

/// Creates widget snippets from a palette definition (`{definitionId}`) or raw
/// Dart (`{source}`), substituting user-provided values for required inputs.
abstract final class SnippetFactory {
  static final RegExp _input = RegExp(r'@input\{([A-Za-z_$][A-Za-z0-9_$]*)\}');

  /// Resolves the definition referenced by [widget] (null for raw source).
  static Future<WidgetDefinition?> definitionOf(EditContext context, Map<String, Object?> widget) async {
    final String? id = widget.optionalString('definitionId');
    return id == null ? null : context.registry.require(id);
  }

  static WidgetSnippet build(
    Map<String, Object?> widget,
    WidgetDefinition? definition,
    NameQualifier names, {
    Map<String, Object?> arguments = const <String, Object?>{},
  }) {
    if (definition == null) {
      final String source = widget.requireString('source').trim();
      ExpressionValues.validate(source);
      return WidgetSnippet(source: source, constCapable: false, label: _labelOf(source));
    }
    final String? template = definition.template;
    if (template == null) {
      throw EngineException('notInstantiable', '${definition.displayName} has no instantiation template.');
    }
    final List<RequiredInput> missing = <RequiredInput>[
      for (final RequiredInput input in definition.requiredInputs)
        if (arguments[input.name] is! String || (arguments[input.name]! as String).trim().isEmpty) input,
    ];
    if (missing.isNotEmpty) {
      throw EngineException(
        'requiresInput',
        '${definition.displayName} needs values for: ${missing.map((RequiredInput i) => '${i.name} (${i.type})').join(', ')}',
        data: <String, Object?>{
          'definitionId': definition.id,
          'inputs': <Map<String, Object?>>[for (final RequiredInput i in missing) i.toJson()],
        },
      );
    }
    final String withInputs = template.replaceAllMapped(_input, (Match m) {
      final String value = (arguments[m.group(1)!]! as String).trim();
      ExpressionValues.validate(value);
      return value;
    });
    final String source = TemplateRenderer.render(withInputs, names, defaultImportId: definition.importId);
    return WidgetSnippet(
      source: source,
      constCapable: definition.constCapable && definition.requiredInputs.isEmpty,
      label: definition.displayName,
    );
  }

  static String _labelOf(String source) {
    final RegExpMatch? m = RegExp(r'^(?:const\s+)?([A-Za-z_$][\w$.]*)').firstMatch(source);
    return m?.group(1) ?? 'widget';
  }
}
