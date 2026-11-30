import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/source_range.dart';

import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../../registry/template_builder.dart';
import '../../registry/widget_definition.dart';
import '../../values/codecs.dart' show dartString;
import '../../values/value_codec.dart';
import '../edit_operation.dart';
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

/// `setEventAction {target, name, action: {kind, …}, overwriteExpression?}`
///
/// Common event actions generated as plain, idiomatic Flutter (no low-code
/// runtime): `navigate` (to a project screen), `snackbar`, `dialog`, `pop`.
/// The callback's arity follows the event's function type.
class SetEventActionOperation extends EditOperation {
  const SetEventActionOperation();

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
    final WidgetDefinition? destination = action['widget'] is String ? await context.registry.require(action['widget']! as String) : null;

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
      final String source = '($callbackParams) => ${_body(action, destination, names)}';
      final TextEdit edit = PropertyEditPlanner(context, node, names, overwriteExpression: true).plan(
        PropertyAssignment(name: event, value: <String, Object?>{'kind': 'expression', 'source': source}),
      );
      builder.addSimpleReplacement(SourceRange(edit.offset, edit.length), edit.replacement);
    });
    return PlannedEdit(
      edits: edits,
      label: 'Set ${node.className}.$event → ${action['kind']}',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }

  static String _abbreviate(String s) => s.length <= 60 ? s : '${s.substring(0, 59)}…';

  String _body(Map<String, Object?> action, WidgetDefinition? destination, NameQualifier names) {
    String w(String name) => names.qualify(name, importId: 'flutter:widgets');
    String m(String name) => names.qualify(name, importId: 'flutter:material');
    String text(Object? value, String fallback) => '${w('Text')}(${dartString(value is String && value.isNotEmpty ? value : fallback)})';
    switch (action['kind']) {
      case 'navigate':
        if (destination == null || destination.template == null || destination.requiredInputs.isNotEmpty) {
          throw EngineException('invalidAction', 'Navigate needs a destination widget that can be created without inputs.');
        }
        final String screen = TemplateRenderer.render(destination.template!, names, defaultImportId: destination.importId);
        final String created = destination.constCapable ? 'const $screen' : screen;
        return '${w('Navigator')}.of(context).push(${m('MaterialPageRoute')}<void>(builder: (context) => $created))';
      case 'snackbar':
        return '${m('ScaffoldMessenger')}.of(context).showSnackBar(const ${m('SnackBar')}(content: ${text(action['message'], 'Done')}))';
      case 'dialog':
        return '${m('showDialog')}<void>(context: context, builder: (context) => ${m('AlertDialog')}('
            'title: const ${text(action['title'], 'Title')}, '
            'content: const ${text(action['message'], 'Message')}, '
            'actions: [${m('TextButton')}(onPressed: () => ${w('Navigator')}.of(context).pop(), child: const ${text(null, 'OK')})]))';
      case 'pop':
        return '${w('Navigator')}.of(context).pop()';
      case 'navigateNamed':
        final Object? route = action['route'];
        if (route is! String || route.isEmpty) throw EngineException('invalidAction', 'navigateNamed needs a route');
        return '${w('Navigator')}.of(context).pushNamed(${dartString(route)})';
      case 'goRoute':
        final Object? route = action['route'];
        if (route is! String || route.isEmpty) throw EngineException('invalidAction', 'goRoute needs a route');
        // The go/push extension methods on BuildContext come from go_router.
        names.qualify('GoRouter', importId: 'package:go_router/go_router.dart');
        return 'context.${action['method'] == 'push' ? 'push' : 'go'}(${dartString(route)})';
    }
    throw EngineException('invalidAction', 'Unknown action ${action['kind']}');
  }
}
