import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/source_range.dart';

import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../../registry/widget_definition.dart';
import '../edit_operation.dart';
import '../edit_support.dart';
import '../snippet_factory.dart';
import '../source_layout.dart';
import '../text_edit.dart';
import '../../values/codecs.dart' show formatNumber;
import '../../values/value_codec.dart';

/// Computes the text edit that places [text] into [slot] of [parent], honoring
/// `before`/`after` siblings (runtime node references) or an `index`.
///
/// Returns null when the single slot is occupied and no [strategy] says what
/// to do (the caller turns that into a [NeedsDecision]).
TextEdit? _placementEdit(
  EditContext context,
  WidgetNode parent,
  Slot slot,
  String text,
  Map<String, Object?> params, {
  required NameQualifier names,
  String? strategy,
}) {
  final NamedArgument? argument = parent.namedArgument(slot.name);
  if (slot.kind == SlotKind.list) {
    if (argument == null) {
      return SourceLayout.insert(
        context.content,
        SeparatedSequence.arguments(parent.arguments),
        '${slot.name}: [$text]',
        before: SourceLayout.insertionAnchorForNamedArgument(parent.arguments, isChildSlot: true),
      );
    }
    final Expression value = argument.argumentExpression.unParenthesized;
    if (value is! ListLiteral) {
      throw EngineException(
        'childrenIsExpression',
        '${parent.displayName}.${slot.name} is computed by `${value.toSource()}`; insert into it in source.',
      );
    }
    final CollectionElement? before = EditSupport.entryIn(context, value, params['before']);
    final CollectionElement? after = EditSupport.entryIn(context, value, params['after']);
    AstNode? anchor = before;
    if (anchor == null && after != null) {
      final int i = value.elements.indexOf(after);
      anchor = i + 1 < value.elements.length ? value.elements[i + 1] : null;
    }
    final Object? index = params['index'];
    if (anchor == null && after == null && index is int && index >= 0 && index < value.elements.length) {
      anchor = value.elements[index];
    }
    return SourceLayout.insert(context.content, SeparatedSequence.list(value), text, before: anchor);
  }

  if (argument == null) {
    if (!slot.parameter.isNamed) {
      throw EngineException('unsupported', 'Cannot add positional slot "${slot.name}".');
    }
    return SourceLayout.insert(
      context.content,
      SeparatedSequence.arguments(parent.arguments),
      '${slot.name}: $text',
      before: SourceLayout.insertionAnchorForNamedArgument(parent.arguments, isChildSlot: true),
    );
  }
  final Expression value = argument.argumentExpression;
  if (value is NullLiteral) return TextEdit(value.offset, value.length, text);
  switch (strategy) {
    case 'replace':
      return TextEdit(value.offset, value.length, text);
    case 'wrapColumn':
    case 'wrapRow':
      final String container = names.qualify(strategy == 'wrapColumn' ? 'Column' : 'Row', importId: 'flutter:widgets');
      final String existing = EditSupport.sourceOf(context, value);
      return TextEdit(value.offset, value.length, '$container(children: [$existing, $text])');
    default:
      return null;
  }
}

bool _isStack(WidgetNode node) {
  final InterfaceElement? element = node.classElement;
  if (element == null) return false;
  bool isStack(InterfaceElement e) => e.name == 'Stack' && e.library.uri.toString().startsWith('package:flutter/');
  return isStack(element) || element.allSupertypes.any((InterfaceType t) => isStack(t.element));
}

NeedsDecision _occupiedDecision(WidgetNode parent, Slot slot) => NeedsDecision(
  message: '${parent.displayName}.${slot.name} already has a widget. What should happen?',
  options: const <DecisionOption>[
    DecisionOption('wrapColumn', 'Put both in a Column', description: 'Column(children: [existing, new])'),
    DecisionOption('wrapRow', 'Put both in a Row', description: 'Row(children: [existing, new])'),
    DecisionOption('replace', 'Replace the existing widget'),
  ],
);

bool _destinationIsConst(WidgetNode parent, Slot slot) {
  final NamedArgument? argument = parent.namedArgument(slot.name);
  final Expression? value = argument?.argumentExpression.unParenthesized;
  if (value is ListLiteral) return value.isConst;
  return parent.isConst;
}

/// `insertWidget {parent, slot?, before?, after?, index?, widget: {definitionId}|{source}, arguments?, strategy?, positioned?, imports?}`
///
/// `imports: [{uri, prefix?}]` (paste) adds the import directives the pasted
/// source needs, through the change builder (no duplicates).
///
/// `positioned: {left, top}` (drops into a Stack) wraps the new widget in
/// `Positioned(left:, top:, child:)` — absolute coordinates only exist inside
/// Stack, matching Flutter's layout model.
class InsertWidgetOperation extends EditOperation {
  const InsertWidgetOperation();

  @override
  String get name => 'insertWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode parent = context.requireNode(params['parent'], role: 'parent');
    final Slot slot = await EditSupport.resolveSlot(context, parent, params.optionalString('slot'));
    final Map<String, Object?> widget = params.requireMap('widget');
    final WidgetDefinition? definition = await SnippetFactory.definitionOf(context, widget);
    final Map<String, Object?> arguments = params.optionalMap('arguments') ?? const <String, Object?>{};
    final String? strategy = params.optionalString('strategy');

    if (slot.kind == SlotKind.single && strategy == null) {
      final Expression? current = parent.namedArgument(slot.name)?.argumentExpression;
      if (current != null && current is! NullLiteral) return _occupiedDecision(parent, slot);
    }

    TextEdit? mine;
    String? snippetText;
    String label = 'Insert widget';
    final List<Object?> imports = (params['imports'] as List<Object?>?) ?? const <Object?>[];
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      for (final Object? i in imports) {
        if (i is! Map || i['uri'] is! String) continue;
        builder.importLibrary(Uri.parse(i['uri']! as String), prefix: i['prefix'] as String?);
      }
      final WidgetSnippet snippet = SnippetFactory.build(widget, definition, names, arguments: arguments);
      label = 'Insert ${snippet.label}';
      snippetText = snippet.render(inConstContext: _destinationIsConst(parent, slot));
      String text = snippetText!;
      final Map<String, Object?>? positioned = params.optionalMap('positioned');
      if (positioned != null && _isStack(parent)) {
        final String p = names.qualify('Positioned', importId: 'flutter:widgets');
        String n(Object? v) => v is num ? formatNumber(v.roundToDouble()) : '0';
        text = '$p(left: ${n(positioned['left'])}, top: ${n(positioned['top'])}, child: ${snippet.render(inConstContext: false)})';
        snippetText = snippet.render(inConstContext: false);
      }
      mine = _placementEdit(context, parent, slot, text, params, names: names, strategy: strategy);
      builder.addSimpleReplacement(SourceRange(mine!.offset, mine!.length), mine!.replacement);
    });
    return PlannedEdit(edits: edits, label: label, anchor: EditSupport.anchorInInsertion(edits, mine!, snippetText!));
  }
}

/// `deleteWidget {target}`
class DeleteWidgetOperation extends EditOperation {
  const DeleteWidgetOperation();

  @override
  String get name => 'deleteWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final TextEdit removal = EditSupport.removalOf(context, node);
    final List<TextEdit> edits = await EditSupport.plain(context, <TextEdit>[removal]);
    final InstanceCreationExpression owner = node.parentLink.owner!;
    return PlannedEdit(
      edits: edits,
      label: 'Delete ${node.displayName}',
      anchor: TextEdits.mapOffset(edits, owner.constructorName.offset, stickToStart: true),
    );
  }
}

/// `moveWidget {target, parent, slot?, before?, after?, index?}` (same file).
///
/// Moves the widget's *original source text* (comments, callbacks and
/// expressions untouched) from its slot to the destination.
class MoveWidgetOperation extends EditOperation {
  const MoveWidgetOperation();

  @override
  String get name => 'moveWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final WidgetNode parent = context.requireNode(params['parent'], role: 'parent');
    if (parent.offset >= node.offset && parent.end <= node.end) {
      throw EngineException('cannotMoveIntoItself', 'A widget cannot be moved into itself.');
    }
    final Slot slot = await EditSupport.resolveSlot(context, parent, params.optionalString('slot'));
    if (slot.kind == SlotKind.single) {
      final Expression? current = parent.namedArgument(slot.name)?.argumentExpression;
      if (current != null && current is! NullLiteral && params['strategy'] == null) return _occupiedDecision(parent, slot);
    }
    final TextEdit removal = EditSupport.removalOf(context, node);
    final String text = EditSupport.sourceOf(context, node.expression);
    TextEdit? mine;
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      mine = _placementEdit(context, parent, slot, text, params, names: names, strategy: params.optionalString('strategy'));
      if (mine!.offset > removal.offset && mine!.offset < removal.end) {
        throw EngineException('noOp', 'The widget is already there.');
      }
      builder.addSimpleReplacement(SourceRange(removal.offset, removal.length), removal.replacement);
      builder.addSimpleReplacement(SourceRange(mine!.offset, mine!.length), mine!.replacement);
    });
    return PlannedEdit(edits: edits, label: 'Move ${node.displayName}', anchor: EditSupport.anchorInInsertion(edits, mine!, text));
  }
}

/// `moveSibling {target, direction: up|down}`: swaps the node's list entry
/// with its neighbour (whole entries, so `if`/`for` wrappers move along).
class MoveSiblingOperation extends EditOperation {
  const MoveSiblingOperation();

  @override
  String get name => 'moveSibling';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String direction = params.requireString('direction');
    final ParentLink link = node.parentLink;
    final ListLiteral? list = link.list;
    if (list == null || link.listEntry == null) {
      throw EngineException('notInList', '${node.displayName} is not in a children list.');
    }
    final int index = list.elements.indexOf(link.listEntry!);
    final int other = direction == 'up' ? index - 1 : index + 1;
    if (other < 0 || other >= list.elements.length) {
      return const PlannedEdit(edits: <TextEdit>[], label: 'No change');
    }
    final CollectionElement a = list.elements[index];
    final CollectionElement b = list.elements[other];
    final String textA = EditSupport.sourceOf(context, a);
    final String textB = EditSupport.sourceOf(context, b);
    final List<TextEdit> edits = await EditSupport.plain(context, <TextEdit>[
      TextEdit(a.offset, a.length, textB),
      TextEdit(b.offset, b.length, textA),
    ]);
    // Node text now starts where the other entry was.
    final int relative = node.creationOffset - a.offset;
    final int anchor = TextEdits.mapOffset(edits, b.offset, stickToStart: true) + relative;
    return PlannedEdit(edits: edits, label: 'Move ${node.displayName} $direction', anchor: anchor);
  }
}

/// `duplicateWidget {target}`: copies the node's source right after it.
class DuplicateWidgetOperation extends EditOperation {
  const DuplicateWidgetOperation();

  @override
  String get name => 'duplicateWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final ParentLink link = node.parentLink;
    final ListLiteral? list = link.list;
    final CollectionElement? entry = link.listEntry;
    if (list == null || entry == null || !identical(entry is Expression ? entry.unParenthesized : entry, node.expression)) {
      throw EngineException(
        'duplicateNeedsList',
        'Only widgets inside a children list can be duplicated. Wrap ${node.displayName} in a Column or Row first.',
      );
    }
    final int index = list.elements.indexOf(entry);
    final AstNode? next = index + 1 < list.elements.length ? list.elements[index + 1] : null;
    final String text = EditSupport.sourceOf(context, entry);
    final TextEdit insertion = SourceLayout.insert(context.content, SeparatedSequence.list(list), text, before: next);
    final List<TextEdit> edits = await EditSupport.plain(context, <TextEdit>[insertion]);
    return PlannedEdit(
      edits: edits,
      label: 'Duplicate ${node.displayName}',
      anchor: EditSupport.anchorInInsertion(edits, insertion, text),
    );
  }
}
