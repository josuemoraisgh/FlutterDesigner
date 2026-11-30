import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import '../engine_exception.dart';
import 'value_codec.dart';

/// Default codec set, most specific first.
ValueCodecRegistry defaultCodecs() => ValueCodecRegistry(<ValueCodec>[
  const ColorCodec(),
  const EdgeInsetsCodec(),
  const BorderRadiusCodec(),
  const BoxConstraintsCodec(),
  const DurationCodec(),
  const IconDataCodec(),
  const BoolCodec(),
  const IntCodec(),
  const DoubleCodec(),
  const StringCodec(),
  const EnumCodec(),
  const PresetCodec(),
]);

// -----------------------------------------------------------------------------
// Literal helpers
// -----------------------------------------------------------------------------

/// Reads numeric literals, including negated ones (`-8`).
num? numericLiteral(Expression expression) {
  final Expression e = expression.unParenthesized;
  if (e is IntegerLiteral) return e.value;
  if (e is DoubleLiteral) return e.value;
  if (e is PrefixExpression && e.operator.lexeme == '-') {
    final num? operand = numericLiteral(e.operand);
    return operand == null ? null : -operand;
  }
  return null;
}

/// Formats a number the way a developer would write it.
String formatNumber(num value, {bool asDouble = false}) {
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt().toString();
  }
  if (value is int) return '$value';
  String text = value.toString();
  if (text.contains('e')) text = value.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '');
  return text;
}

num _requireNum(Object? value, String what) {
  if (value is num && value.isFinite) return value;
  if (value is String) {
    final num? parsed = num.tryParse(value.trim());
    if (parsed != null && parsed.isFinite) return parsed;
  }
  throw EngineException('invalidValue', '$what must be a finite number, got $value');
}

/// Quotes [text] as a single-quoted Dart string literal.
String dartString(String text) {
  final String escaped = text
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r')
      .replaceAll('\t', r'\t');
  return "'$escaped'";
}

// -----------------------------------------------------------------------------
// Primitive codecs
// -----------------------------------------------------------------------------

class BoolCodec extends ValueCodec {
  const BoolCodec();

  @override
  String get editor => 'bool';

  @override
  bool supports(DartType type) => type.isDartCoreBool;

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) =>
      expression is BooleanLiteral ? <String, Object?>{'kind': 'literal', 'value': expression.value} : null;

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'literal') return null;
    final Object? v = value['value'];
    if (v is! bool) throw EngineException('invalidValue', 'Expected a bool, got $v');
    return EncodedValue('$v');
  }
}

class IntCodec extends ValueCodec {
  const IntCodec();

  @override
  String get editor => 'int';

  @override
  bool supports(DartType type) => type.isDartCoreInt;

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    final num? n = numericLiteral(expression);
    return n is int ? <String, Object?>{'kind': 'literal', 'value': n} : null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'literal') return null;
    final num n = _requireNum(value['value'], 'value');
    if (n != n.truncate()) throw EngineException('invalidValue', 'Expected an integer, got $n');
    return EncodedValue('${n.toInt()}');
  }
}

class DoubleCodec extends ValueCodec {
  const DoubleCodec();

  @override
  String get editor => 'double';

  @override
  bool supports(DartType type) => type.isDartCoreDouble || type.isDartCoreNum;

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    final num? n = numericLiteral(expression);
    if (n != null) return <String, Object?>{'kind': 'literal', 'value': n};
    final Expression e = expression.unParenthesized;
    // double.infinity is common for widths.
    if (e is PrefixedIdentifier && e.prefix.name == 'double' && e.identifier.name == 'infinity') {
      return <String, Object?>{'kind': 'preset', 'value': 'infinity', 'className': 'double'};
    }
    return null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] == 'preset' && value['value'] == 'infinity') return const EncodedValue('double.infinity');
    if (value['kind'] != 'literal') return null;
    return EncodedValue(formatNumber(_requireNum(value['value'], 'value')));
  }
}

class StringCodec extends ValueCodec {
  const StringCodec();

  @override
  String get editor => 'string';

  @override
  bool supports(DartType type) => type.isDartCoreString;

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) =>
      expression is SimpleStringLiteral && !expression.isRaw
          ? <String, Object?>{'kind': 'literal', 'value': expression.value}
          : null;

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'literal') return null;
    final Object? v = value['value'];
    if (v is! String) throw EngineException('invalidValue', 'Expected a string, got $v');
    return EncodedValue(dartString(v));
  }
}

// -----------------------------------------------------------------------------
// Enums and static-constant presets
// -----------------------------------------------------------------------------

class EnumCodec extends ValueCodec {
  const EnumCodec();

  @override
  String get editor => 'enum';

  EnumElement? _enumOf(DartType type) {
    if (type is! InterfaceType) return null;
    final InterfaceElement element = type.element;
    return element is EnumElement ? element : null;
  }

  @override
  bool supports(DartType type) => _enumOf(type) != null;

  @override
  Map<String, Object?> hints(DartType type) => <String, Object?>{
    'enumType': _enumOf(type)!.name,
    'values': <String?>[for (final FieldElement c in _enumOf(type)!.constants) c.name],
  };

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    final EnumElement enumElement = _enumOf(type)!;
    final String? name = switch (expression) {
      PrefixedIdentifier(:final SimpleIdentifier prefix, :final SimpleIdentifier identifier)
          when prefix.name == enumElement.name =>
        identifier.name,
      PropertyAccess(:final Expression? target, :final SimpleIdentifier propertyName)
          when target is PrefixedIdentifier && target.identifier.name == enumElement.name =>
        propertyName.name,
      DotShorthandPropertyAccess(:final SimpleIdentifier propertyName) => propertyName.name,
      _ => null,
    };
    if (name == null || !enumElement.constants.any((FieldElement c) => c.name == name)) return null;
    return <String, Object?>{'kind': 'enum', 'value': name};
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'enum') return null;
    final EnumElement enumElement = _enumOf(type)!;
    final Object? name = value['value'];
    if (name is! String || !enumElement.constants.any((FieldElement c) => c.name == name)) {
      throw EngineException('invalidValue', '$name is not a value of ${enumElement.name}');
    }
    if (context.previousUsesDotShorthand) return EncodedValue('.$name');
    final String typeName = context.names.qualify(enumElement.name!, importId: enumElement.library.uri.toString());
    return EncodedValue('$typeName.$name');
  }
}

/// Classes whose presets live on a different class than the parameter type
/// (`AlignmentGeometry` -> `Alignment.center`, `Curve` -> `Curves.easeIn`).
const Map<String, String> _presetHosts = <String, String>{
  'AlignmentGeometry': 'Alignment',
  'Curve': 'Curves',
};

/// Static const fields of the parameter's class (or its preset host) whose
/// type fits the parameter: `FontWeight.bold`, `Alignment.center`…
class PresetCodec extends ValueCodec {
  const PresetCodec();

  @override
  String get editor => 'preset';

  InterfaceElement? _host(DartType type) {
    if (type is! InterfaceType) return null;
    final InterfaceElement element = type.element;
    final String? hostName = _presetHosts[element.name];
    if (hostName == null) return element;
    // The host is declared in the same library family; find it through the
    // library's export namespace of the declaring library.
    final Element? host = element.library.exportNamespace.get2(hostName);
    return host is InterfaceElement ? host : element;
  }

  List<FieldElement> _presets(DartType type) {
    final InterfaceElement? host = _host(type);
    if (host == null || host is EnumElement) return const <FieldElement>[];
    return <FieldElement>[
      for (final FieldElement f in host.fields)
        if (f.isStatic && f.isConst && f.isPublic && _fits(f.type, type)) f,
    ];
  }

  bool _fits(DartType fieldType, DartType parameterType) {
    if (fieldType is! InterfaceType || parameterType is! InterfaceType) return false;
    if (fieldType.element == parameterType.element) return true;
    return fieldType.element.allSupertypes.any((InterfaceType s) => s.element == parameterType.element);
  }

  @override
  bool supports(DartType type) => _presets(type).length >= 2;

  @override
  Map<String, Object?> hints(DartType type) => <String, Object?>{
    'className': _host(type)!.name,
    'values': <String?>[for (final FieldElement f in _presets(type)) f.name],
  };

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    final InterfaceElement host = _host(type)!;
    if (expression is PrefixedIdentifier && expression.prefix.name == host.name) {
      final String name = expression.identifier.name;
      if (_presets(type).any((FieldElement f) => f.name == name)) {
        return <String, Object?>{'kind': 'preset', 'className': host.name, 'value': name};
      }
    }
    if (expression is DotShorthandPropertyAccess) {
      final String name = expression.propertyName.name;
      if (_presets(type).any((FieldElement f) => f.name == name)) {
        return <String, Object?>{'kind': 'preset', 'className': host.name, 'value': name};
      }
    }
    return null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'preset') return null;
    final InterfaceElement host = _host(type)!;
    final Object? name = value['value'];
    if (name is! String || !_presets(type).any((FieldElement f) => f.name == name)) {
      throw EngineException('invalidValue', '$name is not a preset of ${host.name}');
    }
    final String hostName = context.names.qualify(host.name!, importId: host.library.uri.toString());
    return EncodedValue('$hostName.$name');
  }
}

// -----------------------------------------------------------------------------
// Flutter value types
// -----------------------------------------------------------------------------

/// `Color(0xAARRGGBB)`, `Color.fromARGB(a, r, g, b)` and named colors such as
/// `Colors.blue` (decoded with their constant ARGB for swatches).
class ColorCodec extends ValueCodec {
  const ColorCodec();

  @override
  String get editor => 'color';

  @override
  bool supports(DartType type) => FlutterTypes.isExactly(type, FlutterTypes.color);

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    if (expression is InstanceCreationExpression && FlutterTypes.isSubtypeOf(expression.staticType, FlutterTypes.color)) {
      final String? ctor = expression.constructorName.name?.name;
      final List<Expression> args = expression.argumentList.arguments.whereType<Expression>().toList();
      final List<num?> values = args.map(numericLiteral).toList();
      if (ctor == null && args.length == 1 && values.single is int) {
        return <String, Object?>{'kind': 'color', 'argb': values.single, 'form': 'hex'};
      }
      if (ctor == 'fromARGB' && args.length == 4 && values.every((num? v) => v is int)) {
        final List<int> c = values.cast<int>();
        return <String, Object?>{'kind': 'color', 'argb': (c[0] << 24) | (c[1] << 16) | (c[2] << 8) | c[3], 'form': 'argb'};
      }
      return null;
    }
    final Element? element = switch (expression) {
      PrefixedIdentifier() => expression.element,
      PropertyAccess() => expression.propertyName.element,
      _ => null,
    };
    if (element is PropertyAccessorElement) {
      final DartObject? constant = element.variable.computeConstantValue();
      final int? argb = constant == null ? null : ConstantColors.argbOf(constant);
      return <String, Object?>{'kind': 'colorRef', 'ref': expression.toSource(), 'argb': ?argb};
    }
    return null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    switch (value['kind']) {
      case 'color':
        final num argb = _requireNum(value['argb'], 'argb');
        if (argb < 0 || argb > 0xFFFFFFFF || argb != argb.truncate()) {
          throw EngineException('invalidValue', 'argb must be a 32-bit integer');
        }
        final String hex = argb.toInt().toRadixString(16).toUpperCase().padLeft(8, '0');
        final String color = context.names.qualify('Color', importId: 'flutter:widgets');
        return EncodedValue('$color(0x$hex)', needsConstKeyword: true);
      case 'colorRef':
        // e.g. {kind: colorRef, className: Colors, member: blue}
        final Object? className = value['className'];
        final Object? member = value['member'];
        if (className is! String || member is! String) {
          throw EngineException('invalidValue', 'colorRef needs className and member');
        }
        final String host = context.names.qualify(className, importId: (value['importId'] as String?) ?? 'flutter:material');
        return EncodedValue('$host.$member');
    }
    return null;
  }
}

/// Reads ARGB from a constant `Color` instance (supports the float
/// `a/r/g/b` representation and the legacy `value` int).
abstract final class ConstantColors {
  static int? argbOf(DartObject object) {
    final DartObject? a = _field(object, 'a');
    final DartObject? r = _field(object, 'r');
    final DartObject? g = _field(object, 'g');
    final DartObject? b = _field(object, 'b');
    if (a != null && r != null && g != null && b != null) {
      int channel(DartObject o) => ((o.toDoubleValue() ?? 0) * 255).round().clamp(0, 255);
      return (channel(a) << 24) | (channel(r) << 16) | (channel(g) << 8) | channel(b);
    }
    return _field(object, 'value')?.toIntValue();
  }

  static DartObject? _field(DartObject object, String name) {
    DartObject? current = object;
    for (int depth = 0; current != null && depth < 8; depth++) {
      final DartObject? field = current.getField(name);
      if (field != null) return field;
      current = current.getField('(super)');
    }
    return null;
  }
}

/// `EdgeInsets.all/symmetric/only/fromLTRB/zero` with numeric literals.
class EdgeInsetsCodec extends ValueCodec {
  const EdgeInsetsCodec();

  @override
  String get editor => 'edgeInsets';

  @override
  bool supports(DartType type) =>
      FlutterTypes.isExactly(type, FlutterTypes.edgeInsets) || FlutterTypes.isExactly(type, FlutterTypes.edgeInsetsGeometry);

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    if (expression is PrefixedIdentifier &&
        expression.prefix.name == 'EdgeInsets' &&
        expression.identifier.name == 'zero') {
      return _result('zero', 0, 0, 0, 0);
    }
    if (expression is! InstanceCreationExpression) return null;
    if (!FlutterTypes.isExactly(expression.staticType, FlutterTypes.edgeInsets)) return null;
    final String? ctor = expression.constructorName.name?.name;
    final Map<String, num> named = <String, num>{};
    final List<num> positional = <num>[];
    for (final Argument argument in expression.argumentList.arguments) {
      if (argument is NamedArgument) {
        final num? v = numericLiteral(argument.argumentExpression);
        if (v == null) return null;
        named[argument.name.lexeme] = v;
      } else if (argument is Expression) {
        final num? v = numericLiteral(argument);
        if (v == null) return null;
        positional.add(v);
      }
    }
    switch (ctor) {
      case 'all' when positional.length == 1:
        final num v = positional.single;
        return _result('all', v, v, v, v);
      case 'symmetric':
        final num h = named['horizontal'] ?? 0;
        final num v = named['vertical'] ?? 0;
        return _result('symmetric', h, v, h, v);
      case 'only':
        return _result('only', named['left'] ?? 0, named['top'] ?? 0, named['right'] ?? 0, named['bottom'] ?? 0);
      case 'fromLTRB' when positional.length == 4:
        return _result('fromLTRB', positional[0], positional[1], positional[2], positional[3]);
    }
    return null;
  }

  Map<String, Object?> _result(String mode, num left, num top, num right, num bottom) => <String, Object?>{
    'kind': 'edgeInsets',
    'mode': mode,
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
  };

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'edgeInsets') return null;
    final String insets = context.names.qualify('EdgeInsets', importId: 'flutter:widgets');
    num side(String name) => value[name] == null ? 0 : _requireNum(value[name], name);
    final num left = side('left');
    final num top = side('top');
    final num right = side('right');
    final num bottom = side('bottom');
    final String mode = (value['mode'] as String?) ?? 'auto';
    String n(num v) => formatNumber(v);

    if (mode == 'fromLTRB') {
      return EncodedValue('$insets.fromLTRB(${n(left)}, ${n(top)}, ${n(right)}, ${n(bottom)})', needsConstKeyword: true);
    }
    if (left == 0 && top == 0 && right == 0 && bottom == 0 && mode != 'all') {
      return EncodedValue('$insets.zero');
    }
    if ((mode == 'all' || mode == 'auto') && left == top && top == right && right == bottom) {
      return EncodedValue('$insets.all(${n(left)})', needsConstKeyword: true);
    }
    if ((mode == 'symmetric' || mode == 'auto') && left == right && top == bottom) {
      final List<String> parts = <String>[
        if (left != 0) 'horizontal: ${n(left)}',
        if (top != 0) 'vertical: ${n(top)}',
      ];
      return EncodedValue('$insets.symmetric(${parts.join(', ')})', needsConstKeyword: true);
    }
    final List<String> parts = <String>[
      if (left != 0) 'left: ${n(left)}',
      if (top != 0) 'top: ${n(top)}',
      if (right != 0) 'right: ${n(right)}',
      if (bottom != 0) 'bottom: ${n(bottom)}',
    ];
    return EncodedValue('$insets.only(${parts.join(', ')})', needsConstKeyword: true);
  }
}

/// `Duration(milliseconds: 300)` and friends.
class DurationCodec extends ValueCodec {
  const DurationCodec();

  static const Map<String, int> _unitsInMicros = <String, int>{
    'days': Duration.microsecondsPerDay,
    'hours': Duration.microsecondsPerHour,
    'minutes': Duration.microsecondsPerMinute,
    'seconds': Duration.microsecondsPerSecond,
    'milliseconds': Duration.microsecondsPerMillisecond,
    'microseconds': 1,
  };

  @override
  String get editor => 'duration';

  @override
  bool supports(DartType type) => FlutterTypes.isExactly(type, FlutterTypes.duration);

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    if (expression is PrefixedIdentifier && expression.prefix.name == 'Duration' && expression.identifier.name == 'zero') {
      return <String, Object?>{'kind': 'duration', 'milliseconds': 0};
    }
    if (expression is! InstanceCreationExpression || !FlutterTypes.isExactly(expression.staticType, FlutterTypes.duration)) {
      return null;
    }
    int micros = 0;
    for (final Argument argument in expression.argumentList.arguments) {
      if (argument is! NamedArgument) return null;
      final num? v = numericLiteral(argument.argumentExpression);
      final int? unit = _unitsInMicros[argument.name.lexeme];
      if (v == null || unit == null) return null;
      micros += (v * unit).round();
    }
    return <String, Object?>{'kind': 'duration', 'milliseconds': micros / 1000};
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'duration') return null;
    final num ms = _requireNum(value['milliseconds'], 'milliseconds');
    if (ms < 0) throw EngineException('invalidValue', 'Duration must not be negative');
    if (ms == 0) return const EncodedValue('Duration.zero');
    if (ms % 1000 == 0) return EncodedValue('Duration(seconds: ${(ms ~/ 1000)})', needsConstKeyword: true);
    if (ms == ms.truncate()) return EncodedValue('Duration(milliseconds: ${ms.toInt()})', needsConstKeyword: true);
    return EncodedValue('Duration(microseconds: ${(ms * 1000).round()})', needsConstKeyword: true);
  }
}

/// `Icons.settings` / `CupertinoIcons.home`.
class IconDataCodec extends ValueCodec {
  const IconDataCodec();

  static const Map<String, String> _iconHosts = <String, String>{
    'Icons': 'flutter:material',
    'CupertinoIcons': 'flutter:cupertino',
  };

  @override
  String get editor => 'icon';

  @override
  bool supports(DartType type) => FlutterTypes.isExactly(type, FlutterTypes.iconData);

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    if (expression is PrefixedIdentifier && _iconHosts.containsKey(expression.prefix.name)) {
      return <String, Object?>{'kind': 'preset', 'className': expression.prefix.name, 'value': expression.identifier.name};
    }
    return null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'preset') return null;
    final String className = (value['className'] as String?) ?? 'Icons';
    final String? importId = _iconHosts[className];
    final Object? name = value['value'];
    if (importId == null || name is! String || !RegExp(r'^[a-z_$][A-Za-z0-9_$]*$').hasMatch(name)) {
      throw EngineException('invalidValue', 'Invalid icon $className.$name');
    }
    return EncodedValue('${context.names.qualify(className, importId: importId)}.$name');
  }
}


/// `BorderRadius.circular(r)`, `.all(Radius.circular(r))`, `.only(...)`,
/// `.zero` with numeric literals.
class BorderRadiusCodec extends ValueCodec {
  const BorderRadiusCodec();

  static const List<String> corners = <String>['topLeft', 'topRight', 'bottomLeft', 'bottomRight'];

  @override
  String get editor => 'borderRadius';

  @override
  bool supports(DartType type) =>
      FlutterTypes.isExactly(type, FlutterTypes.borderRadius) || FlutterTypes.isExactly(type, FlutterTypes.borderRadiusGeometry);

  num? _radius(Expression e) {
    final Expression x = e.unParenthesized;
    if (x is InstanceCreationExpression && x.constructorName.name?.name == 'circular') {
      final List<Expression> args = x.argumentList.arguments.whereType<Expression>().toList();
      return args.length == 1 ? numericLiteral(args.single) : null;
    }
    if (x is PrefixedIdentifier && x.identifier.name == 'zero') return 0;
    return null;
  }

  Map<String, Object?> _result(String mode, Map<String, num> values) => <String, Object?>{
    'kind': 'borderRadius',
    'mode': mode,
    for (final String c in corners) c: values[c] ?? 0,
  };

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    if (expression is PrefixedIdentifier && expression.prefix.name == 'BorderRadius' && expression.identifier.name == 'zero') {
      return _result('all', const <String, num>{});
    }
    if (expression is! InstanceCreationExpression) return null;
    final String? ctor = expression.constructorName.name?.name;
    final List<Argument> args = expression.argumentList.arguments.toList();
    switch (ctor) {
      case 'circular' when args.length == 1 && args.single is Expression:
        final num? r = numericLiteral(args.single as Expression);
        return r == null ? null : _result('all', <String, num>{for (final String c in corners) c: r});
      case 'all' when args.length == 1 && args.single is Expression:
        final num? r = _radius(args.single as Expression);
        return r == null ? null : _result('all', <String, num>{for (final String c in corners) c: r});
      case 'only':
        final Map<String, num> values = <String, num>{};
        for (final Argument a in args) {
          if (a is! NamedArgument) return null;
          final num? r = _radius(a.argumentExpression);
          if (r == null || !corners.contains(a.name.lexeme)) return null;
          values[a.name.lexeme] = r;
        }
        return _result('only', values);
    }
    return null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'borderRadius') return null;
    final Map<String, num> r = <String, num>{for (final String c in corners) c: value[c] == null ? 0 : _requireNum(value[c], c)};
    final String br = context.names.qualify('BorderRadius', importId: 'flutter:widgets');
    if (r.values.every((num v) => v == 0)) return EncodedValue('$br.zero');
    if (r.values.toSet().length == 1) {
      final String n = formatNumber(r.values.first);
      if (context.inConstContext) {
        return EncodedValue('$br.all(${context.names.qualify('Radius', importId: 'flutter:widgets')}.circular($n))', needsConstKeyword: true);
      }
      return EncodedValue('$br.circular($n)');
    }
    final String radius = context.names.qualify('Radius', importId: 'flutter:widgets');
    final List<String> parts = <String>[
      for (final String c in corners)
        if (r[c] != 0) '$c: $radius.circular(${formatNumber(r[c]!)})',
    ];
    return EncodedValue('$br.only(${parts.join(', ')})', needsConstKeyword: true);
  }
}

/// `BoxConstraints(min/max…)`, `.tightFor(width, height)`, `.expand()`.
class BoxConstraintsCodec extends ValueCodec {
  const BoxConstraintsCodec();

  static const List<String> fields = <String>['minWidth', 'maxWidth', 'minHeight', 'maxHeight'];

  @override
  String get editor => 'boxConstraints';

  @override
  bool supports(DartType type) => FlutterTypes.isExactly(type, FlutterTypes.boxConstraints);

  num? _value(Expression e) {
    final Expression x = e.unParenthesized;
    if (x is PrefixedIdentifier && x.prefix.name == 'double' && x.identifier.name == 'infinity') return double.infinity;
    return numericLiteral(x);
  }

  @override
  Map<String, Object?>? decode(Expression expression, DartType type) {
    if (expression is! InstanceCreationExpression || !FlutterTypes.isExactly(expression.staticType, FlutterTypes.boxConstraints)) {
      return null;
    }
    final String? ctor = expression.constructorName.name?.name;
    final Map<String, num> named = <String, num>{};
    for (final Argument a in expression.argumentList.arguments) {
      if (a is! NamedArgument) return null;
      final num? v = _value(a.argumentExpression);
      if (v == null) return null;
      named[a.name.lexeme] = v;
    }
    num? inf(num? v) => v == double.infinity ? null : v;
    switch (ctor) {
      case null:
        return <String, Object?>{
          'kind': 'boxConstraints',
          'minWidth': named['minWidth'] ?? 0,
          'maxWidth': inf(named['maxWidth']),
          'minHeight': named['minHeight'] ?? 0,
          'maxHeight': inf(named['maxHeight']),
        };
      case 'tightFor':
        return <String, Object?>{
          'kind': 'boxConstraints',
          'minWidth': named['width'] ?? 0,
          'maxWidth': inf(named['width']),
          'minHeight': named['height'] ?? 0,
          'maxHeight': inf(named['height']),
        };
    }
    return null;
  }

  @override
  EncodedValue? encode(Map<String, Object?> value, DartType type, EncodeContext context) {
    if (value['kind'] != 'boxConstraints') return null;
    final String bc = context.names.qualify('BoxConstraints', importId: 'flutter:widgets');
    final List<String> parts = <String>[];
    for (final String f in fields) {
      final Object? raw = value[f];
      if (raw == null) continue;
      final num v = _requireNum(raw, f);
      if (f.startsWith('min') && v == 0) continue;
      parts.add('$f: ${formatNumber(v)}');
    }
    return EncodedValue('$bc(${parts.join(', ')})', needsConstKeyword: true);
  }
}
