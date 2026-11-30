import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/source_range.dart';

import '../../analysis/flutter_types.dart';
import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../../values/value_codec.dart';
import '../edit_operation.dart';
import '../edit_support.dart';
import '../source_layout.dart';
import '../text_edit.dart';

/// `setProperty {target, name, value, overwriteExpression?}`
///
/// Replaces exactly the argument expression (or adds the named argument),
/// leaving every other character of the call untouched. Refuses to replace a
/// non-literal expression with a literal unless `overwriteExpression: true`
/// (the user explicitly switched the property from `fx` to a literal).
class SetPropertyOperation extends EditOperation {
  const SetPropertyOperation();

  @override
  String get name => 'setProperty';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String property = params.requireString('name');
    final Map<String, Object?> value = params.requireMap('value');
    final FormalParameterElement parameter = _requireParameter(node, property);
    final DartType type = parameter.type;
    if (FlutterTypes.isWidget(type) || FlutterTypes.isWidgetList(type)) {
      throw EngineException('isSlot', '"$property" holds widgets; use insert, move or wrap instead.');
    }
    final Expression? existing = node.argumentFor(parameter);
    if (existing != null && value['kind'] != 'expression' && params['overwriteExpression'] != true) {
      final Map<String, Object?> current = context.codecs.decode(existing, type);
      if (current['kind'] == 'expression') {
        throw EngineException(
          'expressionWouldBeOverwritten',
          '"$property" is the Dart expression `${existing.toSource()}`. Switch it to a literal explicitly to replace it.',
          data: <String, Object?>{'source': existing.toSource()},
        );
      }
    }
    if (value['kind'] == 'null' && !FlutterTypes.isNullable(type)) {
      throw EngineException('invalidValue', '"$property" is not nullable.');
    }

    TextEdit? mine;
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      final EncodedValue encoded = context.codecs.encode(value, type, EncodeContext(names: names, previous: existing));
      final bool constContext = existing != null ? existing.inConstantContext : node.isConst;
      final String text = encoded.needsConstKeyword && !constContext ? 'const ${encoded.source}' : encoded.source;
      if (existing != null) {
        mine = TextEdit(existing.offset, existing.length, text);
      } else if (parameter.isNamed) {
        mine = SourceLayout.insert(
          context.content,
          SeparatedSequence.arguments(node.arguments),
          '$property: $text',
          before: SourceLayout.insertionAnchorForNamedArgument(node.arguments, isChildSlot: false),
        );
      } else {
        throw EngineException('unsupported', 'Adding a missing positional argument is not supported.');
      }
      builder.addSimpleReplacement(SourceRange(mine!.offset, mine!.length), mine!.replacement);
    });
    if (existing != null && existing.toSource() == mine!.replacement) {
      return const PlannedEdit(edits: <TextEdit>[], label: 'No change');
    }
    return PlannedEdit(
      edits: edits,
      label: 'Set ${node.className}.$property',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }
}

/// `removeProperty {target, name}`: deletes the argument so the parameter
/// takes its default value.
class RemovePropertyOperation extends EditOperation {
  const RemovePropertyOperation();

  @override
  String get name => 'removeProperty';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String property = params.requireString('name');
    final FormalParameterElement parameter = _requireParameter(node, property);
    if (parameter.isRequired) {
      throw EngineException('requiredProperty', '"$property" is required and cannot be removed.');
    }
    if (!parameter.isNamed) throw EngineException('unsupported', 'Positional arguments cannot be removed.');
    final NamedArgument? argument = node.namedArgument(property);
    if (argument == null) return const PlannedEdit(edits: <TextEdit>[], label: 'No change');
    final TextEdit removal = SourceLayout.remove(context.content, SeparatedSequence.arguments(node.arguments), argument);
    final List<TextEdit> edits = await EditSupport.plain(context, <TextEdit>[removal]);
    return PlannedEdit(
      edits: edits,
      label: 'Reset ${node.className}.$property',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }
}

FormalParameterElement _requireParameter(WidgetNode node, String name) {
  final FormalParameterElement? parameter = node.parameter(name);
  if (parameter == null) {
    throw EngineException('unknownProperty', '${node.displayName} has no parameter "$name".');
  }
  return parameter;
}
