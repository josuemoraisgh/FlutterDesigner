import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/source/source_range.dart';

import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../edit_operation.dart';
import '../source_layout.dart';
import '../text_edit.dart';

/// A widget class that can be turned into another one keeping its
/// arguments: `Row` ↔ `Column`, static ↔ implicitly animated, button kinds.
class WidgetConversion {
  const WidgetConversion(this.from, this.to, {this.importId = 'flutter:widgets', this.add = const <String, String>{}, this.remove = const <String>[]});

  final String from;
  final String to;
  final String importId;

  /// Named arguments added when missing (e.g. the required `duration`).
  final Map<String, String> add;

  /// Named arguments dropped (they do not exist on the target).
  final List<String> remove;
}

/// Data-driven conversion table (open/closed: add rows, not code).
abstract final class WidgetConversions {
  static const String _duration = 'const Duration(milliseconds: 300)';
  static const List<String> _animationArgs = <String>['duration', 'curve', 'onEnd'];

  static const List<WidgetConversion> all = <WidgetConversion>[
    WidgetConversion('Row', 'Column'),
    WidgetConversion('Column', 'Row'),
    WidgetConversion('Container', 'AnimatedContainer', add: <String, String>{'duration': _duration}),
    WidgetConversion('AnimatedContainer', 'Container', remove: _animationArgs),
    WidgetConversion('Opacity', 'AnimatedOpacity', add: <String, String>{'duration': _duration}),
    WidgetConversion('AnimatedOpacity', 'Opacity', remove: _animationArgs),
    WidgetConversion('Padding', 'AnimatedPadding', add: <String, String>{'duration': _duration}),
    WidgetConversion('AnimatedPadding', 'Padding', remove: _animationArgs),
    WidgetConversion('Align', 'AnimatedAlign', add: <String, String>{'duration': _duration}),
    WidgetConversion('AnimatedAlign', 'Align', remove: _animationArgs),
    WidgetConversion('Positioned', 'AnimatedPositioned', add: <String, String>{'duration': _duration}),
    WidgetConversion('AnimatedPositioned', 'Positioned', remove: _animationArgs),
    WidgetConversion('DefaultTextStyle', 'AnimatedDefaultTextStyle', add: <String, String>{'duration': _duration}),
    WidgetConversion('AnimatedDefaultTextStyle', 'DefaultTextStyle', remove: _animationArgs),
    WidgetConversion('ElevatedButton', 'FilledButton', importId: 'flutter:material'),
    WidgetConversion('ElevatedButton', 'OutlinedButton', importId: 'flutter:material'),
    WidgetConversion('ElevatedButton', 'TextButton', importId: 'flutter:material'),
    WidgetConversion('FilledButton', 'ElevatedButton', importId: 'flutter:material'),
    WidgetConversion('FilledButton', 'OutlinedButton', importId: 'flutter:material'),
    WidgetConversion('FilledButton', 'TextButton', importId: 'flutter:material'),
    WidgetConversion('OutlinedButton', 'ElevatedButton', importId: 'flutter:material'),
    WidgetConversion('OutlinedButton', 'FilledButton', importId: 'flutter:material'),
    WidgetConversion('OutlinedButton', 'TextButton', importId: 'flutter:material'),
    WidgetConversion('TextButton', 'ElevatedButton', importId: 'flutter:material'),
    WidgetConversion('TextButton', 'FilledButton', importId: 'flutter:material'),
    WidgetConversion('TextButton', 'OutlinedButton', importId: 'flutter:material'),
  ];

  static List<String> targetsFor(String className) => <String>[
    for (final WidgetConversion c in all)
      if (c.from == className) c.to,
  ];
}

/// `convertWidget {target, to}`: renames the constructor call keeping every
/// argument (and comment) as written; adds/removes only what the target
/// class requires. Validation rejects conversions whose arguments do not
/// fit (e.g. a parameter the target lacks).
class ConvertWidgetOperation extends EditOperation {
  const ConvertWidgetOperation();

  @override
  String get name => 'convertWidget';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String to = params.requireString('to');
    if (node.namedConstructor != null) {
      throw EngineException('unsupported', 'Only unnamed constructors can be converted (${node.displayName}).');
    }
    final WidgetConversion conversion = WidgetConversions.all.firstWhere(
      (WidgetConversion c) => c.from == node.className && c.to == to,
      orElse: () => throw EngineException('noConversion', '${node.className} cannot be converted to $to.'),
    );
    final NamedType type = node.expression.constructorName.type;
    final List<TextEdit> planned = <TextEdit>[];
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      planned.add(TextEdit(type.offset, type.length, names.qualify(conversion.to, importId: conversion.importId)));
      final SeparatedSequence args = SeparatedSequence.arguments(node.arguments);
      for (final String removed in conversion.remove) {
        final NamedArgument? argument = node.namedArgument(removed);
        if (argument != null) planned.add(SourceLayout.remove(context.content, args, argument));
      }
      final List<String> additions = <String>[
        for (final MapEntry<String, String> e in conversion.add.entries)
          if (node.namedArgument(e.key) == null) '${e.key}: ${e.value}',
      ];
      if (additions.isNotEmpty) {
        planned.add(
          SourceLayout.insert(
            context.content,
            args,
            additions.join(', '),
            before: SourceLayout.insertionAnchorForNamedArgument(node.arguments, isChildSlot: false),
          ),
        );
      }
      for (final TextEdit e in planned) {
        builder.addSimpleReplacement(SourceRange(e.offset, e.length), e.replacement);
      }
    });
    return PlannedEdit(
      edits: edits,
      label: 'Convert ${node.className} to ${conversion.to}',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }
}
