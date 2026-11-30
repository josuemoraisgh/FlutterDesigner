import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';

import 'text_edit.dart';

/// A comma-separated, bracketed sequence in source: a list literal's elements
/// or an argument list. Lets insertion/removal logic be written once.
class SeparatedSequence {
  SeparatedSequence(this.items, this.open, this.close);

  factory SeparatedSequence.list(ListLiteral list) =>
      SeparatedSequence(list.elements.toList(), list.leftBracket, list.rightBracket);

  factory SeparatedSequence.arguments(ArgumentList args) =>
      SeparatedSequence(args.arguments.toList(), args.leftParenthesis, args.rightParenthesis);

  final List<AstNode> items;
  final Token open;
  final Token close;
}

/// Text-position computations for minimal, style-preserving edits.
///
/// Pure functions over source + AST positions (no regex over user code):
/// they decide where commas, newlines and indentation go so the result looks
/// hand-written even when the file is not `dart format`-clean.
abstract final class SourceLayout {
  /// Leading whitespace of the line containing [offset].
  static String indentOfLine(String content, int offset) {
    final int lineStart = startOfLine(content, offset);
    int i = lineStart;
    while (i < content.length && (content[i] == ' ' || content[i] == '\t')) {
      i++;
    }
    return content.substring(lineStart, i);
  }

  static int startOfLine(String content, int offset) {
    int i = offset;
    while (i > 0 && content[i - 1] != '\n') {
      i--;
    }
    return i;
  }

  /// Offset just after the end of the line containing [offset] (after `\n`).
  static int endOfLine(String content, int offset) {
    int i = offset;
    while (i < content.length && content[i] != '\n') {
      i++;
    }
    return i < content.length ? i + 1 : i;
  }

  static bool onSameLine(String content, int a, int b) =>
      !content.substring(a < b ? a : b, a < b ? b : a).contains('\n');

  /// Whether [node] starts its own line (only whitespace before it).
  static bool startsLine(String content, int offset) =>
      content.substring(startOfLine(content, offset), offset).trim().isEmpty;

  /// Re-indents continuation lines of [text] so it sits at [indent].
  static String reindent(String text, String indent) {
    final List<String> lines = text.split('\n');
    if (lines.length == 1) return text;
    return <String>[lines.first, for (final String l in lines.skip(1)) l.isEmpty ? l : '$indent$l'].join('\n');
  }

  static String _unit(String content) => content.contains('\t') && !content.contains('  ') ? '\t' : '  ';

  /// Start of [node] including dartdoc/line comments directly attached to it.
  static int startWithComments(AstNode node) {
    Token? comment = node.beginToken.precedingComments;
    return comment?.offset ?? node.offset;
  }

  /// Token right after [node], if it is a comma.
  static Token? trailingComma(AstNode node) {
    final Token? next = node.endToken.next;
    return next != null && next.type == TokenType.COMMA ? next : null;
  }

  /// Inserts [text] as a new item of [sequence], before [before] (or last).
  static TextEdit insert(String content, SeparatedSequence sequence, String text, {AstNode? before}) {
    final List<AstNode> items = sequence.items;
    if (before != null) {
      final int at = startWithComments(before);
      if (startsLine(content, at)) {
        final String indent = indentOfLine(content, at);
        return TextEdit.insert(startOfLine(content, at), '$indent${reindent(text, indent)},\n');
      }
      return TextEdit.insert(at, '${reindent(text, indentOfLine(content, at))}, ');
    }
    if (items.isEmpty) {
      final bool multiline = !onSameLine(content, sequence.open.offset, sequence.close.offset);
      if (multiline) {
        final String closeIndent = indentOfLine(content, sequence.close.offset);
        final String indent = '$closeIndent${_unit(content)}';
        return TextEdit.insert(sequence.open.end, '\n$indent${reindent(text, indent)},');
      }
      return TextEdit.insert(sequence.open.end, text);
    }
    final AstNode last = items.last;
    final Token? comma = trailingComma(last);
    final bool multiline = !onSameLine(content, last.end, sequence.close.offset) && startsLine(content, startWithComments(last));
    if (multiline) {
      final String indent = indentOfLine(content, last.offset);
      final String body = reindent(text, indent);
      return comma != null
          ? TextEdit.insert(comma.end, '\n$indent$body,')
          : TextEdit.insert(last.end, ',\n$indent$body,');
    }
    return comma != null ? TextEdit.insert(comma.end, ' $text,') : TextEdit.insert(last.end, ', $text');
  }

  /// Removes [item] from [sequence] with its separator (and its own line when
  /// it sits on dedicated lines), keeping the rest untouched.
  static TextEdit remove(String content, SeparatedSequence sequence, AstNode item) {
    final List<AstNode> items = sequence.items;
    final int index = items.indexOf(item);
    if (index < 0) throw ArgumentError('Item not in sequence');
    final int start = startWithComments(item);
    final Token? comma = trailingComma(item);
    final int itemEnd = comma?.end ?? item.end;

    if (startsLine(content, start)) {
      // Item occupies its own line(s): delete whole lines when nothing else
      // follows it on its last line.
      final int lineEnd = endOfLine(content, itemEnd);
      final String rest = content.substring(itemEnd, lineEnd).trim();
      if (rest.isEmpty || rest.startsWith('//')) {
        final int from = startOfLine(content, start);
        if (comma == null && index > 0) {
          // Last item without trailing comma: also drop the previous comma.
          final Token? previousComma = trailingComma(items[index - 1]);
          if (previousComma != null) {
            return TextEdit(previousComma.offset, item.end - previousComma.offset, '');
          }
        }
        return TextEdit(from, lineEnd - from, '');
      }
    }
    if (comma != null) {
      int end = comma.end;
      while (end < content.length && content[end] == ' ') {
        end++;
      }
      return TextEdit(start, end - start, '');
    }
    if (index > 0) {
      final Token? previousComma = trailingComma(items[index - 1]);
      if (previousComma != null) return TextEdit(previousComma.offset, item.end - previousComma.offset, '');
    }
    return TextEdit(start, item.end - start, '');
  }

  /// Where a new named argument goes: before the first child/children/builder
  /// style argument (Flutter's `sort_child_properties_last` convention) unless
  /// it is itself a child slot.
  static AstNode? insertionAnchorForNamedArgument(ArgumentList args, {required bool isChildSlot}) {
    if (isChildSlot) return null;
    for (final Argument argument in args.arguments) {
      if (argument is NamedArgument) {
        final String name = argument.name.lexeme;
        if (name == 'child' || name == 'children' || name.endsWith('Builder') || name == 'builder') return argument;
      }
    }
    return null;
  }
}
