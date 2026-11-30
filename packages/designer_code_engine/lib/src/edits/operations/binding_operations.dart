import 'package:analyzer/source/source_range.dart';

import '../../binding/binding_model.dart';
import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../../registry/template_builder.dart';
import '../edit_operation.dart';
import '../text_edit.dart';
import 'property_operations.dart';

/// `bindProperty {target, name, path?, candidate}` — binds a property to a
/// value listed by the `bindings` request (§20 "binding" mode).
///
/// The candidate id is re-resolved at the widget, so only values valid at
/// this position (in scope, matching type) are written. When the value's
/// recipe needs a rebuilding wrapper (`ValueListenableBuilder`, `Obx`,
/// `Observer`…), the widget is wrapped; the widget itself stays selected.
class BindPropertyOperation extends EditOperation {
  const BindPropertyOperation();

  @override
  String get name => 'bindProperty';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String property = params.requireString('name');
    final List<String> path = <String>[for (final Object? p in (params['path'] as List<Object?>?) ?? const <Object?>[]) '$p'];
    final BindingCandidate candidate = await context.bindings.candidate(
      node,
      context.unit,
      name: property,
      path: path,
      id: params.requireString('candidate'),
    );
    final ReactiveWrap? wrap = candidate.wrap;
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      final String source = TemplateRenderer.render(candidate.template, names, defaultImportId: 'flutter:widgets');
      final TextEdit edit = PropertyEditPlanner(context, node, names, overwriteExpression: true).plan(
        PropertyAssignment(name: property, path: path, value: <String, Object?>{'kind': 'expression', 'source': source}),
      );
      builder.addSimpleReplacement(SourceRange(edit.offset, edit.length), edit.replacement);
      if (wrap != null) {
        const String child = r'$child';
        final int split = wrap.template.indexOf(child);
        if (split < 0) throw EngineException('invalidRecipe', 'The wrap of ${wrap.widget} lacks \$child.');
        final String before = TemplateRenderer.render(wrap.template.substring(0, split), names, defaultImportId: 'flutter:widgets');
        final String after = TemplateRenderer.render(wrap.template.substring(split + child.length), names, defaultImportId: 'flutter:widgets');
        builder.addSimpleInsertion(node.offset, before);
        builder.addSimpleInsertion(node.end, after);
      }
    });
    final String label = <String>[...path, property].join('.');
    return PlannedEdit(
      edits: edits,
      label: 'Bind ${node.className}.$label → ${candidate.label}',
      // The bound widget stays selected (after the wrapper, when wrapped).
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: wrap == null),
    );
  }
}
