import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';

import '../analysis/flutter_types.dart';
import '../registry/template_builder.dart';
import 'binding_scope.dart';
import 'project_symbols.dart';

/// The widget must be wrapped to rebuild when the value changes:
/// `ValueListenableBuilder(valueListenable: counter, builder: (context, value, _) => …)`.
class ReactiveWrap {
  const ReactiveWrap({required this.listenable, required this.variable});

  /// Expression of the `ValueListenable` (plain source, visible in scope).
  final String listenable;

  /// Name of the builder parameter holding the current value.
  final String variable;
}

/// A root value a property can be bound to (`_count`, `widget.cliente`,
/// `context.watch<Cart>()`, `ref.watch(todosProvider)`), before member
/// expansion and type matching.
class ValueSource {
  const ValueSource({
    required this.template,
    required this.label,
    required this.type,
    required this.group,
    this.reactive = true,
    this.note,
    this.wrap,
  });

  /// Dart source with `@{Name|import}` / `@use{…}` placeholders.
  final String template;

  /// What the user reads (`context.watch<Cart>()`).
  final String label;
  final DartType type;

  /// Picker group (`State`, `Widget`, `Provider`, `Riverpod`…).
  final String group;

  /// The UI updates when the value changes.
  final bool reactive;
  final String? note;
  final ReactiveWrap? wrap;
}

/// A value at a position of matching type, ready to be written as a
/// property argument.
class BindingCandidate {
  const BindingCandidate({
    required this.template,
    required this.label,
    required this.group,
    required this.type,
    required this.reactive,
    this.conversion,
    this.note,
    this.wrap,
  });

  final String template;
  final String label;
  final String group;
  final DartType type;
  final bool reactive;

  /// How the value was adapted to the parameter type (`toString`,
  /// `default`, `toDouble`), or null when assignable as is.
  final String? conversion;
  final String? note;
  final ReactiveWrap? wrap;

  /// Stable identity at a position (the IDE sends it back to bind).
  String get id => wrap == null ? template : '${wrap!.listenable}=>$template';

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'expression': TemplateRenderer.display(template),
    'label': label,
    'group': group,
    'type': type.getDisplayString(),
    'reactive': reactive,
    'conversion': ?conversion,
    'note': ?note,
    if (wrap != null) 'wrapsWith': 'ValueListenableBuilder(${wrap!.listenable})',
  };
}

/// A value the user supplies for an action (`@arg{name}` in its template).
class ActionArgument {
  const ActionArgument(this.name, this.type);

  final String name;
  final String type;

  Map<String, Object?> toJson() => <String, Object?>{'name': name, 'type': type};
}

/// An event action contributed by a state-management adapter, generated as
/// plain Dart (`setState(() => _count++)`, `context.read<Cart>().add(item)`,
/// `ref.read(todosProvider.notifier).clear()`).
class StateAction {
  const StateAction({
    required this.id,
    required this.label,
    required this.group,
    required this.template,
    this.arguments = const <ActionArgument>[],
  });

  final String id;
  final String label;
  final String group;

  /// Callback body with `@{…}`, `@use{…}` and `@arg{…}` placeholders.
  final String template;
  final List<ActionArgument> arguments;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'group': group,
    'code': TemplateRenderer.display(template),
    'arguments': <Map<String, Object?>>[for (final ActionArgument a in arguments) a.toJson()],
  };
}

/// What adapters see when contributing sources/actions at a position.
class BindingEnvironment {
  const BindingEnvironment(this.scope, this.symbols);

  final BindingScope scope;
  final ProjectSymbols symbols;
}

/// Contributes value sources (data binding, §20).
abstract interface class BindingSourceProvider {
  Iterable<ValueSource> sources(BindingEnvironment environment);
}

/// Contributes event actions (§31 "Select Action").
abstract interface class EventActionProvider {
  Iterable<StateAction> actions(BindingEnvironment environment);
}

/// Members reachable from a value (`cliente.nome`, `todos.length`,
/// `asyncValue.value`), used to expand sources into bindable paths.
abstract final class MemberPaths {
  /// Members of library types worth binding to.
  static const Map<String, List<String>> _libraryMembers = <String, List<String>>{
    'String': <String>['length', 'isEmpty', 'isNotEmpty'],
    'Iterable': <String>['length', 'isEmpty', 'isNotEmpty'],
    'List': <String>['length', 'isEmpty', 'isNotEmpty'],
    'Set': <String>['length', 'isEmpty', 'isNotEmpty'],
    'Map': <String>['length', 'isEmpty', 'isNotEmpty'],
    'AsyncValue': <String>['value', 'isLoading', 'hasError', 'hasValue'],
  };

  /// `(name, type)` of the bindable members of [type].
  static Iterable<(String, DartType)> of(DartType type, BindingScope scope) sync* {
    final DartType base = scope.typeSystem.promoteToNonNull(type);
    if (base is! InterfaceType) return;
    final InterfaceElement element = base.element;
    if (scope.isProjectElement(element)) {
      final Set<String> seen = <String>{};
      for (final InterfaceType t in <InterfaceType>[base, ...base.allSupertypes]) {
        if (!scope.isProjectElement(t.element)) continue;
        for (final GetterElement getter in t.getters) {
          final String? name = getter.name;
          if (name == null || getter.isStatic || name.startsWith('_') || !seen.add(name)) continue;
          yield (name, getter.returnType);
        }
      }
      return;
    }
    final List<String>? known = _libraryMembers[element.name];
    if (known == null) return;
    for (final String name in known) {
      final GetterElement? getter = base.lookUpGetter(name, scope.library);
      if (getter != null) yield (name, getter.returnType);
    }
  }
}

/// Adapts a value of one type to a parameter of another, idiomatically:
/// assignable as is; `x ?? ''` for a nullable value; `'$x'` for text;
/// `x.toDouble()` for an `int` into a `double`.
abstract final class BindingConversions {
  static (String, String?)? adapt(String template, DartType source, bool nullableReceiver, DartType target, TypeSystem ts) {
    if (source is DynamicType || source is InvalidType || source is VoidType || source is NeverType) return null;
    if (target is DynamicType) return (template, null);
    final bool nullable = nullableReceiver || FlutterTypes.isNullable(source);
    final DartType base = ts.promoteToNonNull(source);
    final bool targetNullable = FlutterTypes.isNullable(target);
    final DartType targetBase = ts.promoteToNonNull(target);
    if (!nullable && ts.isAssignableTo(base, target)) return (template, null);
    if (nullable && targetNullable && ts.isAssignableTo(base, targetBase)) return (template, null);
    if (nullable && ts.isAssignableTo(base, targetBase)) {
      final String? fallback = _fallback(base);
      if (fallback != null) return ('$template ?? $fallback', 'default');
    }
    if (targetBase.isDartCoreString && !base.isDartCoreString) {
      return (nullable ? "'\${$template ?? ''}'" : _interpolate(template), 'toString');
    }
    if (targetBase.isDartCoreDouble && base.isDartCoreInt) {
      return (nullable ? '($template ?? 0).toDouble()' : '$template.toDouble()', 'toDouble');
    }
    return null;
  }

  static String? _fallback(DartType type) {
    if (type.isDartCoreString) return "''";
    if (type.isDartCoreBool) return 'false';
    if (type.isDartCoreInt || type.isDartCoreNum) return '0';
    if (type.isDartCoreDouble) return '0.0';
    return null;
  }

  static final RegExp _identifier = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

  static String _interpolate(String template) =>
      _identifier.hasMatch(template) ? "'\$$template'" : "'\${$template}'";
}

/// Expands [ValueSource]s into member paths and keeps those matching the
/// parameter type: grouped in source order (nearest scopes first), direct
/// matches before conversions within a group.
class BindingCandidateCollector {
  BindingCandidateCollector(this.scope, this.target, {this.maxDepth = 2, this.limit = 400});

  final BindingScope scope;
  final DartType target;
  final int maxDepth;
  final int limit;

  List<BindingCandidate> collect(Iterable<ValueSource> sources) {
    final List<BindingCandidate> found = <BindingCandidate>[];
    final Set<String> seen = <String>{};
    void visit(ValueSource root, String template, String label, DartType type, bool nullableReceiver, int depth) {
      if (found.length >= limit) return;
      final (String, String?)? adapted = BindingConversions.adapt(template, type, nullableReceiver, target, scope.typeSystem);
      if (adapted != null) {
        final BindingCandidate candidate = BindingCandidate(
          template: adapted.$1,
          label: label,
          group: root.group,
          type: type,
          reactive: root.reactive,
          conversion: adapted.$2,
          note: root.note,
          wrap: root.wrap,
        );
        if (seen.add(candidate.id)) found.add(candidate);
      }
      if (depth >= maxDepth) return;
      final bool nullable = nullableReceiver || FlutterTypes.isNullable(type);
      final String access = nullable ? '?.' : '.';
      for (final (String name, DartType memberType) in MemberPaths.of(type, scope)) {
        visit(root, '$template$access$name', '$label$access$name', memberType, nullable, depth + 1);
      }
    }

    final Map<String, int> groupOrder = <String, int>{};
    for (final ValueSource source in sources) {
      groupOrder.putIfAbsent(source.group, () => groupOrder.length);
      visit(source, source.template, source.label, source.type, false, 0);
    }
    int rank(BindingCandidate c) => groupOrder[c.group]! * 2 + (c.conversion == null ? 0 : 1);
    final List<BindingCandidate> ordered = List<BindingCandidate>.of(found);
    // List.sort is not stable: sort by (rank, original index).
    final Map<BindingCandidate, int> index = <BindingCandidate, int>{
      for (int i = 0; i < found.length; i++) found[i]: i,
    };
    ordered.sort((BindingCandidate a, BindingCandidate b) {
      final int byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : index[a]!.compareTo(index[b]!);
    });
    return ordered;
  }
}
