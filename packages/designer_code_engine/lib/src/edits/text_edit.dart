import 'package:analyzer/source/line_info.dart';

/// A replacement of `[offset, offset + length)` in an original text.
class TextEdit {
  const TextEdit(this.offset, this.length, this.replacement);

  factory TextEdit.insert(int offset, String text) => TextEdit(offset, 0, text);
  factory TextEdit.delete(int offset, int length) => TextEdit(offset, length, '');

  final int offset;
  final int length;
  final String replacement;

  int get end => offset + length;

  Map<String, Object?> toJson() => <String, Object?>{'offset': offset, 'length': length, 'replacement': replacement};

  @override
  String toString() => 'TextEdit($offset, $length, ${replacement.length > 40 ? '${replacement.substring(0, 40)}…' : replacement})';
}

/// Pure functions over [TextEdit] lists.
abstract final class TextEdits {
  /// Applies non-overlapping [edits] (expressed against [text]) at once.
  static String apply(String text, List<TextEdit> edits) {
    final List<TextEdit> sorted = sortedDescending(edits);
    String result = text;
    int? lastStart;
    for (final TextEdit edit in sorted) {
      if (lastStart != null && edit.end > lastStart) {
        throw ArgumentError('Overlapping edits: $edit');
      }
      result = result.replaceRange(edit.offset, edit.end, edit.replacement);
      lastStart = edit.offset;
    }
    return result;
  }

  static List<TextEdit> sortedDescending(List<TextEdit> edits) {
    final List<TextEdit> sorted = List<TextEdit>.of(edits);
    // Same offset: apply the later-declared insertion first so declaration
    // order is preserved in the output.
    final Map<TextEdit, int> order = <TextEdit, int>{for (int i = 0; i < edits.length; i++) edits[i]: i};
    sorted.sort((TextEdit a, TextEdit b) {
      final int byOffset = b.offset.compareTo(a.offset);
      return byOffset != 0 ? byOffset : order[b]!.compareTo(order[a]!);
    });
    return sorted;
  }

  /// Maps an offset of the original text to the edited text. Offsets inside a
  /// replaced range map to the start of its replacement; offsets at an
  /// insertion point map *after* the inserted text unless [stickToStart].
  static int mapOffset(List<TextEdit> edits, int offset, {bool stickToStart = false}) {
    int delta = 0;
    final List<TextEdit> ascending = List<TextEdit>.of(edits)
      ..sort((TextEdit a, TextEdit b) => a.offset.compareTo(b.offset));
    for (final TextEdit edit in ascending) {
      if (edit.end < offset || (edit.end == offset && edit.length > 0)) {
        delta += edit.replacement.length - edit.length;
      } else if (edit.length == 0 && edit.offset == offset && !stickToStart) {
        delta += edit.replacement.length;
      } else if (edit.offset < offset && offset < edit.end) {
        return edit.offset + delta;
      }
    }
    return offset + delta;
  }

  /// Smallest single edit transforming [before] into [after].
  static TextEdit minimalDiff(String before, String after) {
    int start = 0;
    final int maxStart = before.length < after.length ? before.length : after.length;
    while (start < maxStart && before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    int endBefore = before.length;
    int endAfter = after.length;
    while (endBefore > start && endAfter > start && before.codeUnitAt(endBefore - 1) == after.codeUnitAt(endAfter - 1)) {
      endBefore--;
      endAfter--;
    }
    return TextEdit(start, endBefore - start, after.substring(start, endAfter));
  }

  /// Maps [offset] from [before] to [after] when the two differ only in
  /// whitespace and commas (what `dart format` changes). Counts significant
  /// characters, so it is immune to re-indentation and trailing-comma changes.
  static int mapThroughFormatting(String before, String after, int offset) {
    bool significant(int c) => c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D && c != 0x2C;
    int count = 0;
    for (int i = 0; i < offset && i < before.length; i++) {
      if (significant(before.codeUnitAt(i))) count++;
    }
    int seen = 0;
    for (int i = 0; i < after.length; i++) {
      if (!significant(after.codeUnitAt(i))) continue;
      if (seen == count) return i;
      seen++;
    }
    return after.length;
  }
}

/// 1-based line/column position.
class LineColumn {
  const LineColumn(this.line, this.column);

  final int line;
  final int column;

  static LineColumn of(String content, int offset) {
    final CharacterLocation location = LineInfo.fromContent(content).getLocation(offset);
    return LineColumn(location.lineNumber, location.columnNumber);
  }

  static int offsetOf(LineInfo lineInfo, int line, int column) {
    if (line < 1 || line > lineInfo.lineCount) {
      throw RangeError.range(line, 1, lineInfo.lineCount, 'line');
    }
    return lineInfo.getOffsetOfLine(line - 1) + column - 1;
  }

  Map<String, Object?> toJson() => <String, Object?>{'line': line, 'column': column};
}
