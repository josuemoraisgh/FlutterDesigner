import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/source_range.dart';

import '../../analysis/flutter_types.dart';
import '../../engine_exception.dart';
import '../../model/argument_host.dart';
import '../../model/widget_node.dart';
import '../../values/value_codec.dart';
import '../edit_operation.dart';
import '../edit_support.dart';
import '../source_layout.dart';
import '../text_edit.dart';

/// One property assignment: `path` walks into composite values
/// (`['style']` + name `fontSize` edits `Text(style: TextStyle(fontSize: …))`).
class PropertyAssignment {
  PropertyAssignment({required this.name, required this.value, this.path = const <String>[]});

  factory PropertyAssignment.fromJson(Map<String, Object?> json) => PropertyAssignment(
    name: json.requireString('name'),
    value: json.requireMap('value'),
    path: <String>[for (final Object? p in (json['path'] as List<Object?>?) ?? const <Object?>[]) '$p'],
  );

  final String name;
  final Map<String, Object?> value;
  final List<String> path;

  String get label => <String>[...path, name].join('.');
}

/// Computes the minimal edit for a [PropertyAssignment] on a widget.
///
/// Walks composite values through [ArgumentHost]s (constructor calls and
/// `copyWith` calls); creates missing intermediate objects
/// (`style: TextStyle(fontSize: 18)`); edits non-literal values idiomatically
/// with `copyWith` (`Theme.of(context).textTheme.bodyLarge?.copyWith(…)`).
class PropertyEditPlanner {
  PropertyEditPlanner(this.context, this.node, this.names, {required this.overwriteExpression});

  final EditContext context;
  final WidgetNode node;
  final NameQualifier names;
  final bool overwriteExpression;

  ResolvedUnitResult get _unit => context.unit;

  TextEdit plan(PropertyAssignment a) {
    ArgumentHost host = ArgumentHost.creation(node.expression);
    for (int i = 0; i < a.path.length; i++) {
      final String segment = a.path[i];
      final FormalParameterElement parameter = _require(host, segment);
      final Expression? argument = host.argumentFor(parameter);
      if (argument == null) {
        final _Created created = _create(parameter.type, a.path.sublist(i + 1), a.name, a.value, hostIsConst: host.isConst);
        return _insertNamed(host, '$segment: ${created.render(inConstContext: host.isConst)}');
      }
      final ArgumentHost? nested = ArgumentHost.of(argument);
      if (nested != null) {
        host = nested;
        continue;
      }
      final MethodElement? copyWith = CompositeTypes.copyWithOf(argument.staticType);
      if (copyWith != null && i == a.path.length - 1) {
        return _viaCopyWith(argument, copyWith, a);
      }
      throw EngineException(
        'expressionNotEditable',
        '"${a.path.take(i + 1).join('.')}" is the expression `${argument.toSource()}`; edit it as an expression.',
      );
    }
    return _setLeaf(host, a);
  }

  FormalParameterElement _require(ArgumentHost host, String name) {
    final FormalParameterElement? parameter = host.parameter(name);
    if (parameter == null) throw EngineException('unknownProperty', '${host.typeName} has no parameter "$name".');
    return parameter;
  }

  TextEdit _setLeaf(ArgumentHost host, PropertyAssignment a) {
    final FormalParameterElement parameter = _require(host, a.name);
    final DartType type = parameter.type;
    if (FlutterTypes.isWidget(type) || FlutterTypes.isWidgetList(type)) {
      throw EngineException('isSlot', '"${a.name}" holds widgets; use insert, move or wrap instead.');
    }
    if (a.value['kind'] == 'null' && !FlutterTypes.isNullable(type)) {
      throw EngineException('invalidValue', '"${a.label}" is not nullable.');
    }
    final Expression? existing = host.argumentFor(parameter);
    if (existing != null && a.value['kind'] != 'expression' && !overwriteExpression) {
      final Map<String, Object?> current = context.codecs.decode(existing, type);
      if (current['kind'] == 'expression') {
        throw EngineException(
          'expressionWouldBeOverwritten',
          '"${a.label}" is the Dart expression `${existing.toSource()}`. Switch it to a literal explicitly to replace it.',
          data: <String, Object?>{'source': existing.toSource()},
        );
      }
    }
    final bool constContext = existing != null ? existing.inConstantContext : host.isConst;
    final EncodedValue encoded = context.codecs.encode(
      a.value,
      type,
      EncodeContext(names: names, previous: existing, inConstContext: constContext),
    );
    final String text = encoded.needsConstKeyword && !constContext ? 'const ${encoded.source}' : encoded.source;
    if (existing != null) return TextEdit(existing.offset, existing.length, text);
    if (!parameter.isNamed) throw EngineException('unsupported', 'Adding a missing positional argument is not supported.');
    return _insertNamed(host, '${a.name}: $text');
  }

  TextEdit _insertNamed(ArgumentHost host, String text) => SourceLayout.insert(
    context.content,
    SeparatedSequence.arguments(host.arguments),
    text,
    before: SourceLayout.insertionAnchorForNamedArgument(host.arguments, isChildSlot: false),
  );

  /// Builds `Type(seg: Type2(leaf: value))` for a missing composite value.
  _Created _create(DartType type, List<String> rest, String leaf, Map<String, Object?> value, {required bool hostIsConst}) {
    final InterfaceElement? cls = CompositeTypes.concreteClass(type, _unit);
    final ConstructorElement? ctor = cls?.unnamedConstructor;
    if (cls == null || ctor == null) {
      throw EngineException('notComposite', '${type.getDisplayString()} cannot be created by the property editor.');
    }
    final String className = names.qualify(cls.name!, importId: cls.library.uri.toString());
    FormalParameterElement param(String name) {
      for (final FormalParameterElement p in ctor.formalParameters) {
        if (p.name == name && p.isNamed) return p;
      }
      throw EngineException('unknownProperty', '${cls.name} has no named parameter "$name".');
    }

    if (rest.isEmpty) {
      final FormalParameterElement p = param(leaf);
      final bool chainConst = ctor.isConst && value['kind'] != 'expression';
      final EncodedValue encoded = context.codecs.encode(
        value,
        p.type,
        EncodeContext(names: names, inConstContext: chainConst || hostIsConst),
      );
      final bool constCapable = chainConst && (encoded.needsConstKeyword || _looksConst(encoded.source));
      final String inner = encoded.needsConstKeyword && !constCapable && !hostIsConst ? 'const ${encoded.source}' : encoded.source;
      return _Created('$className($leaf: $inner)', constCapable: constCapable);
    }
    final FormalParameterElement p = param(rest.first);
    final _Created child = _create(p.type, rest.sublist(1), leaf, value, hostIsConst: hostIsConst);
    return _Created(
      '$className(${rest.first}: ${child.render(inConstContext: true, nested: true)})',
      constCapable: ctor.isConst && child.constCapable,
    );
  }

  /// Literals, enum/static references and const constructor calls.
  bool _looksConst(String source) => !source.contains('(') || source.startsWith('const ');

  TextEdit _viaCopyWith(Expression argument, MethodElement copyWith, PropertyAssignment a) {
    FormalParameterElement? leaf;
    for (final FormalParameterElement p in copyWith.formalParameters) {
      if (p.name == a.name) leaf = p;
    }
    if (leaf == null) throw EngineException('unknownProperty', 'copyWith has no parameter "${a.name}".');
    final EncodedValue encoded = context.codecs.encode(a.value, leaf.type, EncodeContext(names: names));
    final String value = encoded.needsConstKeyword ? 'const ${encoded.source}' : encoded.source;
    final bool nullable = argument.staticType?.nullabilitySuffix == NullabilitySuffix.question;
    final String receiver = EditSupport.sourceOf(context, argument);
    return TextEdit(argument.offset, argument.length, '$receiver${nullable ? '?.' : '.'}copyWith(${a.name}: $value)');
  }
}

class _Created {
  _Created(this.source, {required this.constCapable});

  final String source;
  final bool constCapable;

  String render({required bool inConstContext, bool nested = false}) =>
      constCapable && !inConstContext && !nested ? 'const $source' : source;
}

/// Merges insertions at the same offset (several new named arguments in the
/// same argument list) so the change builder sees non-conflicting edits.
List<TextEdit> mergeInsertions(List<TextEdit> edits) {
  final Map<int, TextEdit> inserts = <int, TextEdit>{};
  final List<TextEdit> result = <TextEdit>[];
  for (final TextEdit e in edits) {
    if (e.length != 0) {
      result.add(e);
      continue;
    }
    final TextEdit? previous = inserts[e.offset];
    inserts[e.offset] = previous == null ? e : TextEdit(e.offset, 0, previous.replacement + e.replacement);
  }
  return <TextEdit>[...result, ...inserts.values];
}

/// `setProperty {target, name, value, path?, overwriteExpression?}`
///
/// Replaces exactly the argument expression (or adds the named argument),
/// leaving every other character of the call untouched. Refuses to replace a
/// non-literal expression with a literal unless `overwriteExpression: true`.
class SetPropertyOperation extends EditOperation {
  const SetPropertyOperation();

  @override
  String get name => 'setProperty';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    return SetPropertiesOperation.planAll(
      context,
      context.requireNode(params['target']),
      <PropertyAssignment>[PropertyAssignment.fromJson(params)],
      overwriteExpression: params['overwriteExpression'] == true,
    );
  }
}

/// `setProperties {target, values: [{name, path?, value}], overwriteExpression?}`
/// — several assignments in one transaction/undo step (e.g. Positioned
/// left+top after a drag).
class SetPropertiesOperation extends EditOperation {
  const SetPropertiesOperation();

  @override
  String get name => 'setProperties';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final Object? values = params['values'];
    if (values is! List || values.isEmpty) throw EngineException('invalidParams', 'values must be a non-empty list');
    return planAll(
      context,
      context.requireNode(params['target']),
      <PropertyAssignment>[for (final Object? v in values) PropertyAssignment.fromJson((v! as Map).cast<String, Object?>())],
      overwriteExpression: params['overwriteExpression'] == true,
    );
  }

  static Future<OperationOutcome> planAll(
    EditContext context,
    WidgetNode node,
    List<PropertyAssignment> assignments, {
    required bool overwriteExpression,
  }) async {
    final List<TextEdit> planned = <TextEdit>[];
    final List<TextEdit> edits = await context.buildEdits((builder, names) {
      final PropertyEditPlanner planner = PropertyEditPlanner(context, node, names, overwriteExpression: overwriteExpression);
      for (final PropertyAssignment a in assignments) {
        final TextEdit edit = planner.plan(a);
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
      label: assignments.length == 1
          ? 'Set ${node.className}.${assignments.single.label}'
          : 'Set ${assignments.map((PropertyAssignment a) => a.label).join(', ')} on ${node.className}',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }
}

/// `removeProperty {target, name, path?}`: deletes the argument so the
/// parameter takes its default value.
class RemovePropertyOperation extends EditOperation {
  const RemovePropertyOperation();

  @override
  String get name => 'removeProperty';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String property = params.requireString('name');
    final List<String> path = <String>[for (final Object? p in (params['path'] as List<Object?>?) ?? const <Object?>[]) '$p'];
    ArgumentHost host = ArgumentHost.creation(node.expression);
    for (final String segment in path) {
      final Expression? argument = host.named(segment)?.argumentExpression;
      final ArgumentHost? nested = argument == null ? null : ArgumentHost.of(argument);
      if (nested == null) return const PlannedEdit(edits: <TextEdit>[], label: 'No change');
      host = nested;
    }
    final FormalParameterElement? parameter = host.parameter(property);
    if (parameter == null) throw EngineException('unknownProperty', '${host.typeName} has no parameter "$property".');
    if (parameter.isRequired) {
      throw EngineException('requiredProperty', '"$property" is required and cannot be removed.');
    }
    if (!parameter.isNamed) throw EngineException('unsupported', 'Positional arguments cannot be removed.');
    final NamedArgument? argument = host.named(property);
    if (argument == null) return const PlannedEdit(edits: <TextEdit>[], label: 'No change');
    final TextEdit removal = SourceLayout.remove(context.content, SeparatedSequence.arguments(host.arguments), argument);
    final List<TextEdit> edits = await EditSupport.plain(context, <TextEdit>[removal]);
    return PlannedEdit(
      edits: edits,
      label: 'Reset ${node.className}.${<String>[...path, property].join('.')}',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }
}
