import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/source/source_range.dart';

import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../../registry/template_builder.dart';
import '../../registry/widget_definition.dart';
import '../edit_operation.dart';
import '../edit_support.dart';
import '../text_edit.dart';

/// `wrapWidget {target, wrapper: definitionId}` or `{target, template}` where
/// the template is `@{Class}(…, child: $child)` (e.g. Positioned with
/// coordinates computed by the IDE).
///
/// Inserts the wrapper's text before and after the node: the wrapped widget's
/// own source is not touched at all.
class WrapWidgetOperation extends EditOperation {
  const WrapWidgetOperation();

  @override
  String get name => 'wrapWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String? rawTemplate = params.optionalString('template');
    final WidgetDefinition? definition = rawTemplate == null ? await context.registry.require(params.requireString('wrapper')) : null;
    final String template = rawTemplate ?? definition!.wrapTemplate ?? _genericWrapTemplate(definition!);
    final String importId = definition?.importId ?? 'flutter:widgets';
    final String wrapperName = definition?.displayName ?? (RegExp(r'@\{([A-Za-z_$][\w$]*)').firstMatch(template)?.group(1) ?? 'widget');
    const String placeholder = r'$child';
    final int split = template.indexOf(placeholder);
    if (split < 0) throw EngineException('invalidTemplate', 'Wrap template of $wrapperName lacks \$child');

    TextEdit? prefixEdit;
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      final String prefix = TemplateRenderer.render(template.substring(0, split), names, defaultImportId: importId);
      final String suffix = TemplateRenderer.render(template.substring(split + placeholder.length), names, defaultImportId: importId);
      prefixEdit = TextEdit.insert(node.offset, prefix);
      builder.addSimpleInsertion(node.offset, prefix);
      builder.addSimpleInsertion(node.end, suffix);
    });
    return PlannedEdit(
      edits: edits,
      label: 'Wrap ${node.displayName} with $wrapperName',
      anchor: EditSupport.anchorInInsertion(edits, prefixEdit!, prefixEdit!.replacement),
    );
  }

  String _genericWrapTemplate(WidgetDefinition definition) {
    final String? slot = definition.defaultSlot;
    if (slot == null) {
      throw EngineException('cannotWrap', '${definition.displayName} does not declare a child slot to wrap with.');
    }
    final String ctor = definition.constructor == null ? '' : '.${definition.constructor}';
    return slot == 'children'
        ? '@{${definition.className}}$ctor($slot: [\$child])'
        : '@{${definition.className}}$ctor($slot: \$child)';
  }
}

/// `unwrapWidget {target}`: replaces the node by its only child, or splices
/// its children into the parent list.
class UnwrapWidgetOperation extends EditOperation {
  const UnwrapWidgetOperation();

  @override
  String get name => 'unwrapWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final List<AstNode> children = <AstNode>[];
    bool fromList = false;
    for (final Slot slot in EditSupport.slotsOf(node)) {
      final Expression? value = node.argumentFor(slot.parameter)?.unParenthesized;
      if (value == null || value is NullLiteral) continue;
      if (slot.kind == SlotKind.list) {
        if (value is! ListLiteral) {
          throw EngineException('cannotUnwrap', '${node.displayName}.${slot.name} is an expression; unwrap in source.');
        }
        children.addAll(value.elements);
        fromList = true;
      } else {
        children.add(value);
      }
    }
    if (children.isEmpty) {
      throw EngineException('cannotUnwrap', '${node.displayName} has no child to keep.');
    }
    final ParentLink link = node.parentLink;
    final bool parentIsList = link.list != null && identical(_unparen(link.listEntry), node.expression);
    final bool singleWidgetChild = children.length == 1 && children.single is Expression;
    if (!singleWidgetChild && !parentIsList) {
      throw EngineException(
        'cannotUnwrap',
        '${node.displayName} has ${children.length} children; unwrapping needs a single child or a parent children list.',
      );
    }
    if (fromList && !parentIsList && children.single is! Expression) {
      throw EngineException('cannotUnwrap', 'The only child is a collection `if`/`for`; it needs a parent list.');
    }
    final String replacement = children.map((AstNode c) => EditSupport.sourceOf(context, c)).join(', ');
    final TextEdit edit = TextEdit(node.offset, node.length, replacement);
    final List<TextEdit> edits = await context.buildEdits((builder, _) {
      builder.addSimpleReplacement(SourceRange(edit.offset, edit.length), edit.replacement);
    });
    final AstNode first = children.first;
    final int relative = first is InstanceCreationExpression ? first.constructorName.offset - first.offset : 0;
    final int anchor = TextEdits.mapOffset(edits, node.offset, stickToStart: true) + relative;
    return PlannedEdit(edits: edits, label: 'Unwrap ${node.displayName}', anchor: anchor);
  }

  static AstNode? _unparen(AstNode? node) => node is Expression ? node.unParenthesized : node;
}
