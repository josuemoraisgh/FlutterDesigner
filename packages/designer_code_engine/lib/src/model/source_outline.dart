import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';

import '../edits/text_edit.dart';
import 'widget_node.dart';

/// Source widget tree of one file: every widget constructor call nested under
/// the call that receives it, grouped by declaration (`build`, helpers…).
///
/// Unlike the runtime tree it shows *templates* once (loops/builders) and
/// marks conditional/generated nodes, so the IDE can explain why the runtime
/// tree differs (Runtime Tree ≠ Source Tree).
abstract final class SourceOutline {
  static Map<String, Object?> build(ResolvedUnitResult unit) {
    final List<WidgetNode> widgets = NodeLocator(unit.unit).widgets;
    final Map<int, List<WidgetNode>> childrenOf = <int, List<WidgetNode>>{};
    final List<WidgetNode> roots = <WidgetNode>[];
    for (final WidgetNode w in widgets) {
      final InstanceCreationExpression? owner = w.parentLink.owner;
      if (owner == null) {
        roots.add(w);
      } else {
        childrenOf.putIfAbsent(owner.offset, () => <WidgetNode>[]).add(w);
      }
    }

    Map<String, Object?> toJson(WidgetNode node) {
      final ParentLink link = node.parentLink;
      final LineColumn at = LineColumn.of(unit.content, node.creationOffset);
      return <String, Object?>{
        'className': node.className,
        'displayName': node.displayName,
        'line': at.line,
        'column': at.column,
        'offset': node.offset,
        'end': node.end,
        'kind': link.kind.name,
        'slot': ?link.slot,
        if (link.declaration != null) 'declaration': _name(link.declaration!),
        'children': <Map<String, Object?>>[
          for (final WidgetNode child in childrenOf[node.offset] ?? const <WidgetNode>[]) toJson(child),
        ],
      };
    }

    return <String, Object?>{
      'path': unit.path,
      'roots': <Map<String, Object?>>[for (final WidgetNode r in roots) toJson(r)],
    };
  }

  static String? _name(Declaration declaration) => switch (declaration) {
    MethodDeclaration() => declaration.name.lexeme,
    FunctionDeclaration() => declaration.name.lexeme,
    VariableDeclaration() => declaration.name.lexeme,
    _ => null,
  };
}
