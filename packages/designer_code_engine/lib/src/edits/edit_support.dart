import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/source/source_range.dart';

import '../analysis/flutter_types.dart';
import '../engine_exception.dart';
import '../model/widget_node.dart';
import '../registry/widget_definition.dart';
import 'edit_operation.dart';
import 'source_layout.dart';
import 'text_edit.dart';

/// Kind of a widget slot parameter.
enum SlotKind { single, list }

/// A widget-typed parameter of a constructor call.
class Slot {
  const Slot(this.parameter, this.kind);

  final FormalParameterElement parameter;
  final SlotKind kind;

  String get name => parameter.name!;
}

/// Shared helpers for structural operations (single place for slot rules,
/// list-entry resolution and anchors).
abstract final class EditSupport {
  /// Wraps plain text edits through the change builder (keeps one code path
  /// for conflict detection) — no imports involved.
  static Future<List<TextEdit>> plain(EditContext context, List<TextEdit> edits) {
    return context.buildEdits((builder, _) {
      for (final TextEdit e in edits) {
        builder.addSimpleReplacement(SourceRange(e.offset, e.length), e.replacement);
      }
    });
  }

  static List<Slot> slotsOf(WidgetNode node) => <Slot>[
    for (final FormalParameterElement p in node.parameters)
      if (p.name != null && FlutterTypes.isWidgetList(p.type))
        Slot(p, SlotKind.list)
      else if (p.name != null && FlutterTypes.isWidget(p.type))
        Slot(p, SlotKind.single),
  ];

  /// Explicit slot, else the registry's default, else conventional names.
  static Future<Slot> resolveSlot(EditContext context, WidgetNode parent, String? requested) async {
    final List<Slot> slots = slotsOf(parent);
    if (slots.isEmpty) {
      throw EngineException('noSlot', '${parent.displayName} cannot contain child widgets.');
    }
    if (requested != null) {
      for (final Slot s in slots) {
        if (s.name == requested) return s;
      }
      throw EngineException('unknownSlot', '${parent.displayName} has no widget slot "$requested".');
    }
    final WidgetDefinition? definition = await context.registry.forClass(parent.className);
    final String? preferred = definition?.defaultSlot;
    for (final String name in <String>[?preferred, 'children', 'child', 'body', 'content', 'title']) {
      for (final Slot s in slots) {
        if (s.name == name) return s;
      }
    }
    for (final Slot s in slots) {
      if (parent.argumentFor(s.parameter) == null) return s;
    }
    return slots.first;
  }

  /// The direct element of [list] that contains the widget at [target].
  static CollectionElement? entryIn(EditContext context, ListLiteral list, Object? target) {
    if (target == null) return null;
    final WidgetNode? node = context.findNode(target);
    if (node == null) return null;
    final ParentLink link = node.parentLink;
    if (identical(link.list, list)) return link.listEntry;
    return null;
  }

  /// Offset of the constructor name inside [snippet] text.
  static int creationOffsetIn(String snippet) {
    final RegExpMatch? m = RegExp(r'^\s*(?:const\s+)?').firstMatch(snippet);
    return m?.end ?? 0;
  }

  /// Anchor for text [needle] inserted by [mine], after all [edits].
  static int anchorInInsertion(List<TextEdit> edits, TextEdit mine, String needle) {
    int delta = 0;
    for (final TextEdit e in edits) {
      if (e.offset == mine.offset && e.length == mine.length && e.replacement == mine.replacement) continue;
      if (e.offset < mine.offset || (e.offset == mine.offset && e.length == 0 && mine.length > 0)) {
        delta += e.replacement.length - e.length;
      }
    }
    final int within = mine.replacement.indexOf(needle);
    return mine.offset + delta + (within < 0 ? 0 : within) + creationOffsetIn(needle);
  }

  /// The source text of a list entry or argument value.
  static String sourceOf(EditContext context, AstNode node) => context.content.substring(node.offset, node.end);

  /// Builds the edit that removes [node] from its parent, or throws a
  /// descriptive refusal when that would break the code.
  static TextEdit removalOf(EditContext context, WidgetNode node) {
    final ParentLink link = node.parentLink;
    final InstanceCreationExpression? owner = link.owner;
    if (owner == null) {
      throw EngineException(
        'cannotDeleteRoot',
        '${node.displayName} is the root expression of its declaration; delete or replace it in source.',
      );
    }
    final ListLiteral? list = link.list;
    if (list != null) {
      final CollectionElement entry = link.listEntry!;
      final AstNode unwrapped = entry is Expression ? entry.unParenthesized : entry;
      if (identical(unwrapped, node.expression)) {
        return SourceLayout.remove(context.content, SeparatedSequence.list(list), entry);
      }
      if (entry is IfElement && entry.elseElement == null) {
        final CollectionElement then = entry.thenElement;
        if (then is Expression && identical(then.unParenthesized, node.expression)) {
          return SourceLayout.remove(context.content, SeparatedSequence.list(list), entry);
        }
      }
      throw EngineException(
        'insideControlFlow',
        '${node.displayName} is produced by a collection `for`/`if-else`/spread; edit that construct in source.',
      );
    }
    final Argument? argument = link.argument;
    final Expression? value = switch (argument) {
      NamedArgument() => argument.argumentExpression,
      Expression() => argument,
      _ => null,
    };
    if (argument is! NamedArgument || value == null || !identical(value.unParenthesized, node.expression)) {
      throw EngineException(
        'insideExpression',
        '${node.displayName} is part of a larger expression (e.g. a conditional); edit it in source.',
      );
    }
    final WidgetNode ownerNode = WidgetNode(owner);
    final FormalParameterElement? parameter = ownerNode.parameter(argument.name.lexeme);
    if (parameter != null && parameter.isRequired && !FlutterTypes.isNullable(parameter.type)) {
      throw EngineException(
        'requiredSlot',
        '${ownerNode.displayName}.${argument.name.lexeme} is required. Unwrap ${ownerNode.displayName} or replace this widget instead.',
      );
    }
    return SourceLayout.remove(context.content, SeparatedSequence.arguments(owner.argumentList), argument);
  }
}
