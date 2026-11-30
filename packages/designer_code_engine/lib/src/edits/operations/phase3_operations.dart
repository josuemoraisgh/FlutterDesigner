import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/source_range.dart';

import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../edit_operation.dart';
import '../event_actions.dart';
import '../text_edit.dart';
import 'property_operations.dart';

/// `setPropertyMany {targets: [{line, column}], name, path?, value, overwriteExpression?}`
///
/// The same assignment on several widgets (multi-selection) as ONE
/// transaction and one undo step.
class SetPropertyManyOperation extends EditOperation {
  const SetPropertyManyOperation();

  @override
  String get name => 'setPropertyMany';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final Object? targets = params['targets'];
    if (targets is! List || targets.isEmpty) throw EngineException('invalidParams', 'targets must be a non-empty list');
    final List<WidgetNode> nodes = <WidgetNode>[for (final Object? t in targets) context.requireNode(t)];
    final PropertyAssignment assignment = PropertyAssignment.fromJson(params);
    final bool overwrite = params['overwriteExpression'] == true;
    final List<TextEdit> planned = <TextEdit>[];
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      for (final WidgetNode node in nodes) {
        final TextEdit edit = PropertyEditPlanner(context, node, names, overwriteExpression: overwrite).plan(assignment);
        final bool unchanged = edit.length > 0 && context.content.substring(edit.offset, edit.end) == edit.replacement;
        if (!unchanged) planned.add(edit);
      }
      for (final TextEdit e in mergeInsertions(planned)) {
        builder.addSimpleReplacement(SourceRange(e.offset, e.length), e.replacement);
      }
    });
    if (planned.isEmpty) return const PlannedEdit(edits: <TextEdit>[], label: 'No change');
    return PlannedEdit(
      edits: edits,
      label: 'Set ${assignment.label} on ${nodes.length} widgets',
      anchor: TextEdits.mapOffset(edits, nodes.first.creationOffset, stickToStart: true),
    );
  }
}

/// `setEventAction {target, name, action: {kind, …}, strategy?}`
///
/// Common event actions generated as plain, idiomatic Flutter (no low-code
/// runtime). Each `kind` is an [EventActionBuilder] (navigate, snackbar,
/// dialog, pop, named routes, go_router, state management); the callback's
/// arity follows the event's function type.
class SetEventActionOperation extends EditOperation {
  const SetEventActionOperation({this.builders = defaultEventActions});

  final List<EventActionBuilder> builders;

  @override
  String get name => 'setEventAction';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String event = params.requireString('name');
    final Map<String, Object?> action = params.requireMap('action');
    final FormalParameterElement? parameter = node.parameter(event);
    final DartType? type = parameter?.type;
    if (type is! FunctionType) throw EngineException('notAnEvent', '${node.displayName}.$event is not a callback parameter.');
    final String kind = action.requireString('kind');
    final EventActionBuilder builder = builders.firstWhere(
      (EventActionBuilder b) => b.kind == kind,
      orElse: () => throw EngineException('invalidAction', 'Unknown action $kind'),
    );
    final ActionRenderer render = await builder.prepare(action, context, node);

    final Expression? existing = node.argumentFor(parameter!);
    final bool replace = params['strategy'] == 'replace' || action['overwrite'] == true;
    if (existing != null && existing is! NullLiteral && !replace) {
      return NeedsDecision(
        message: '$event already has code (`${_abbreviate(existing.toSource())}`). Replace it with the new action?',
        options: const <DecisionOption>[DecisionOption('replace', 'Replace the existing code')],
      );
    }
    final int arity = type.formalParameters.where((FormalParameterElement p) => p.isPositional).length;
    final String callbackParams = List<String>.generate(arity, (int i) => '_' * (i + 1)).join(', ');
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      final String source = '($callbackParams) => ${render(names)}';
      final TextEdit edit = PropertyEditPlanner(context, node, names, overwriteExpression: true).plan(
        PropertyAssignment(name: event, value: <String, Object?>{'kind': 'expression', 'source': source}),
      );
      builder.addSimpleReplacement(SourceRange(edit.offset, edit.length), edit.replacement);
    });
    return PlannedEdit(
      edits: edits,
      label: 'Set ${node.className}.$event → ${action['label'] ?? kind}',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }

  static String _abbreviate(String s) => s.length <= 60 ? s : '${s.substring(0, 59)}…';
}
