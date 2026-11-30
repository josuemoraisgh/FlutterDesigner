import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/type.dart';

import '../engine_exception.dart';

/// Resolves how a class name must be written in the edited file, scheduling
/// an import when needed (and an import prefix on name conflicts).
abstract interface class NameQualifier {
  /// [importId] is either a concrete URI (`package:fl_chart/fl_chart.dart`)
  /// or a library family (`flutter:widgets`, `flutter:material`,
  /// `flutter:cupertino`) resolved per project (material_ui vs SDK).
  String qualify(String className, {required String importId});

  /// Makes [name] resolvable without referencing it by name in the source:
  /// extension members (`context.watch` needs `WatchContext`). Imports
  /// [importId] only when nothing named [name] is already in scope (e.g. a
  /// package re-exporting it, as flutter_bloc re-exports provider's).
  void require(String name, {required String importId});
}

/// Result of encoding a property value as Dart source.
class EncodedValue {
  const EncodedValue(this.source, {this.needsConstKeyword = false});

  /// Expression source *without* a leading `const`.
  final String source;

  /// The expression is a const-capable constructor call: prefix `const` when
  /// the destination is not already a const context.
  final bool needsConstKeyword;
}

/// Context for [ValueCodec.encode].
class EncodeContext {
  const EncodeContext({required this.names, this.previous, this.inConstContext = false});

  final NameQualifier names;

  /// The destination is already a const context (some idioms differ, e.g.
  /// `BorderRadius.circular` is not const but `BorderRadius.all` is).
  final bool inConstContext;

  /// Existing argument expression (to preserve style, e.g. dot shorthands).
  final Expression? previous;

  bool get previousUsesDotShorthand =>
      previous is DotShorthandPropertyAccess || previous is DotShorthandConstructorInvocation;
}

/// Converts between Dart expressions of one family of types and the JSON
/// value model used by the property editor.
///
/// Open/closed: support for a new type (BorderRadius, TextStyle, a package
/// type…) is added by registering a new codec in [ValueCodecRegistry],
/// without modifying existing codecs or the operations that use them.
abstract class ValueCodec {
  const ValueCodec();

  /// Editor kind reported to the IDE (`bool`, `enum`, `color`…).
  String get editor;

  /// Whether this codec edits parameters of [type].
  bool supports(DartType type);

  /// Extra editor information (enum values, presets…).
  Map<String, Object?> hints(DartType type) => const <String, Object?>{};

  /// Decodes [expression]; null when it is not a value this codec can show
  /// structurally (the UI then shows it as an expression `fx`).
  Map<String, Object?>? decode(Expression expression, DartType type);

  /// Encodes [value] (JSON from the IDE); null when [value]'s kind is not
  /// handled by this codec.
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context);
}

/// Ordered set of codecs: the first codec supporting a type wins.
class ValueCodecRegistry {
  ValueCodecRegistry(List<ValueCodec> codecs) : _codecs = List<ValueCodec>.unmodifiable(codecs);

  final List<ValueCodec> _codecs;

  List<ValueCodec> get codecs => _codecs;

  ValueCodec? codecFor(DartType type) {
    for (final ValueCodec codec in _codecs) {
      if (codec.supports(type)) return codec;
    }
    return null;
  }

  /// Describes the current value of an argument.
  Map<String, Object?> decode(Expression expression, DartType type) {
    final String source = expression.toSource();
    if (expression is NullLiteral) return <String, Object?>{'kind': 'null', 'source': source};
    final ValueCodec? codec = codecFor(type);
    final Map<String, Object?>? decoded = codec?.decode(expression.unParenthesized, type);
    if (decoded != null) return <String, Object?>{...decoded, 'source': source};
    return <String, Object?>{'kind': 'expression', 'source': source};
  }

  /// Encodes [value] for a parameter of [type].
  EncodedValue encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    final Object? kind = value['kind'];
    if (kind == 'expression') return ExpressionValues.encode(value['source']);
    if (kind == 'null') return const EncodedValue('null');
    for (final ValueCodec codec in _codecs) {
      if (!codec.supports(type)) continue;
      final EncodedValue? encoded = codec.encode(value, type, context);
      if (encoded != null) return encoded;
    }
    throw EngineException('unsupportedValue', 'Cannot encode $value for parameter type ${type.getDisplayString()}');
  }
}

/// Raw Dart expressions typed by the user (`fx` mode).
abstract final class ExpressionValues {
  static EncodedValue encode(Object? source) {
    if (source is! String || source.trim().isEmpty) {
      throw EngineException('invalidValue', 'An expression value needs non-empty "source".');
    }
    validate(source);
    return EncodedValue(source.trim());
  }

  /// Ensures [source] parses as exactly one Dart expression.
  static void validate(String source) {
    final ParseStringResult result = parseString(content: 'final __v = (${source.trim()});', throwIfDiagnostics: false);
    if (result.errors.isNotEmpty) {
      throw EngineException(
        'invalidExpression',
        'Not a valid Dart expression: ${result.errors.first.message}',
        data: <String, Object?>{'source': source},
      );
    }
  }
}
