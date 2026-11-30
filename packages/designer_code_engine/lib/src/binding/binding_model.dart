import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';

import '../analysis/flutter_types.dart';
import '../registry/template_builder.dart';
import 'binding_scope.dart';
import 'inference/inferred_state.dart';
import 'inference/package_graph.dart';
import 'inference/state_apis.dart';
import 'project_symbols.dart';

/// The widget must be wrapped to rebuild when the value changes
/// (`ValueListenableBuilder(…)`, `Obx(() => …)`, `Observer(…)`), as declared
/// by a state recipe.
class ReactiveWrap {
  const ReactiveWrap({required this.template, required this.subject, required this.widget});

  /// Template around the bound widget: `$child` marks where it goes.
  final String template;

  /// What the wrap listens to (shown to the user; part of the candidate id).
  final String subject;

  /// Wrapper widget class name.
  final String widget;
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
    this.nullable = false,
    this.conversions = true,
    this.maxDepth,
    this.coreMembers = true,
    this.note,
    this.wrap,
  });

  /// How many members deep this source is expanded (null: the default).
  final int? maxDepth;

  /// Whether `length`/`isEmpty` of `dart:` collections are offered (not for
  /// framework data such as `ThemeData.extensions`).
  final bool coreMembers;

  /// Dart source with `@{Name|import}` / `@use{…}` placeholders.
  final String template;

  /// What the user reads (`context.watch<Cart>()`).
  final String label;
  final DartType type;

  /// The value may be null even if [type] is not (`snapshot.data`).
  final bool nullable;

  /// Whether `'$x'` / `x.toDouble()` adaptations are offered for its paths
  /// (off for broad sources such as context accessors: direct matches only).
  final bool conversions;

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
  String get id => wrap == null ? template : '${wrap!.subject}=>$template';

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'expression': TemplateRenderer.display(template),
    'label': label,
    'group': group,
    'type': type.getDisplayString(),
    'reactive': reactive,
    'conversion': ?conversion,
    'note': ?note,
    if (wrap != null) 'wrapsWith': '${wrap!.widget}(${wrap!.subject})',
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

/// A value read from a `BuildContext`, found by the analyzer in the project,
/// the edited file's imports or the pubspec dependencies:
/// `Theme.of({context})`, `MediaQuery.sizeOf({context})`,
/// `AppLocalizations.of({context})!`, `{context}.l10n` (extension getter).
class ContextAccessor {
  const ContextAccessor({
    required this.template,
    required this.type,
    required this.group,
    required this.inScope,
    this.sdk = false,
    this.project = false,
    this.data = true,
  });

  /// Template with a `{context}` placeholder and `@{…}`/`@use{…}` names.
  final String template;
  final DartType type;

  /// Declaring class or extension (`Theme`, `MediaQuery`, `BuildContext`).
  final String group;

  /// Declared in the project or a library the file already imports (its
  /// methods are offered as actions too).
  final bool inScope;

  /// Declared by the Flutter SDK.
  final bool sdk;

  /// Declared by the project (generated localizations, app extensions).
  final bool project;

  /// Returns immutable data (ThemeData, Size…) rather than machinery
  /// (NavigatorState…): only data is offered for binding; machinery only
  /// for actions (`Navigator.of(context).pop()`).
  final bool data;
}

/// What adapters see when contributing sources/actions at a position.
class BindingEnvironment {
  const BindingEnvironment(
    this.scope,
    this.symbols, {
    this.provided = const <String, List<InterfaceType>>{},
    this.accessors = const <ContextAccessor>[],
    this.apis = StateApis.empty,
    this.graph,
    this.reactivity,
    this.targetIsText = false,
  });

  final BindingScope scope;
  final ProjectSymbols symbols;

  /// Types the app registers with its dependencies (by API package, and by
  /// `package/DeclaringClass`).
  final Map<String, List<InterfaceType>> provided;
  final List<ContextAccessor> accessors;

  /// State APIs found in the dependencies (lookups, keys, wrappers).
  final StateApis apis;
  final PackageGraph? graph;
  final Reactivity? reactivity;

  /// The property being bound takes text.
  final bool targetIsText;

  /// Shown by state inference with its wrapper, or a handle/key: not a
  /// plain scope value.
  bool isStateful(DartType type) {
    if (reactivity?.isStateObject(type) ?? false) return true;
    for (final KeyLookup key in apis.keyLookups) {
      final ClassRef handle = ClassRef(key.handle.library.uri.toString(), key.handle.name!);
      final ClassRef keyRef = ClassRef(key.key.library.uri.toString(), key.key.name!);
      if (FlutterTypes.isSubtypeOf(type, handle) || FlutterTypes.isSubtypeOf(type, keyRef)) return true;
    }
    return false;
  }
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
/// `Theme.of(context).colorScheme.primary`), for any type: public instance
/// getters of the type and its supertypes, except `Object` members,
/// deprecated ones, widgets and contexts.
abstract final class MemberPaths {
  /// Plumbing by name, whatever library declares it.
  static const Set<String> _skipped = <String>{'hashCode', 'runtimeType', 'hasListeners', 'mounted'};

  /// Members worth binding to on `dart:` types (`int.isEven`,
  /// `String.runes`, `List.reversed.first` are noise).
  static const Map<String, List<String>> _coreMembers = <String, List<String>>{
    'Iterable': <String>['length', 'isEmpty', 'isNotEmpty'],
    'List': <String>['length', 'isEmpty', 'isNotEmpty'],
    'Set': <String>['length', 'isEmpty', 'isNotEmpty'],
    'Map': <String>['length', 'isEmpty', 'isNotEmpty'],
  };

  /// Framework plumbing whose members are not data (`mounted`, `widget`,
  /// `context`, `hasListeners`…).
  static const List<ClassRef> _plumbing = <ClassRef>[
    FlutterTypes.state,
    FlutterTypes.changeNotifier,
    ClassRef.movable('package:flutter/src/foundation/change_notifier.dart', 'Listenable', alsoIn: <String>['package:listen/']),
    ClassRef.inPackage('flutter', 'Diagnosticable'),
    ClassRef.inPackage('flutter', 'DiagnosticableTree'),
  ];

  /// What a reactive container holds, by ecosystem convention
  /// (ValueNotifier/Signal/Rx/Observable `value`, Bloc `state`, snapshot `data`).
  static const Set<String> _held = <String>{'value', 'state', 'data'};

  /// `(name, type)` of the bindable members of [type]. For a reactive
  /// container ([isContainer]), members it inherits from outside the project
  /// are plumbing — except the value it holds.
  static Iterable<(String, DartType)> of(DartType type, BindingScope scope, {bool Function(DartType type)? isContainer, bool core = true}) sync* {
    final DartType base = scope.typeSystem.promoteToNonNull(type);
    if (base is! InterfaceType || base.isDartCoreObject) return;
    if (FlutterTypes.isWidget(base) || FlutterTypes.isSubtypeOf(base, FlutterTypes.buildContext)) return;
    // dart:core/async/collection types only expose collection sizes;
    // dart:ui types (Size, Offset, Rect) are data with useful members.
    final String library = base.element.library.uri.toString();
    if (library.startsWith('dart:') && library != 'dart:ui') {
      if (!core) return;
      for (final String name in _coreMembers[base.element.name] ?? const <String>[]) {
        final GetterElement? getter = base.lookUpGetter(name, scope.library);
        if (getter != null) yield (name, getter.returnType);
      }
      return;
    }
    final bool container = isContainer?.call(base) ?? false;
    // A project class inherits plumbing from packages (Cubit.isClosed,
    // GetxController.listeners, MobX Store.context): only the value it holds
    // is data. Its own members are all data.
    final bool projectType = scope.isProjectElement(base.element);
    final Set<String> seen = <String>{};
    for (final InterfaceType t in <InterfaceType>[base, ...base.allSupertypes]) {
      if (t.isDartCoreObject || _plumbing.any((ClassRef ref) => ref.matches(t.element))) continue;
      final bool foreign = !scope.isProjectElement(t.element);
      final bool sameLibrary = t.element.library == scope.library;
      for (final GetterElement getter in t.getters) {
        final String? name = getter.name;
        if (name == null || getter.isStatic || _skipped.contains(name) || !seen.add(name)) continue;
        if ((container || projectType) && foreign && !_held.contains(name)) continue;
        if (name.startsWith('_') && !sameLibrary) continue;
        if (getter.metadata.hasDeprecated || getter.variable.metadata.hasDeprecated) continue;
        if (getter.metadata.hasProtected || getter.metadata.hasVisibleForTesting || getter.metadata.hasInternal) continue;
        if (getter.variable.metadata.hasInternal || name.startsWith('debug')) continue;
        yield (name, getter.returnType);
      }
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
    if (targetBase.isDartCoreString && _hasMeaningfulText(base)) {
      return (nullable ? "'\${$template ?? ''}'" : _interpolate(template), 'toString');
    }
    if (targetBase.isDartCoreDouble && base.isDartCoreInt) {
      return (nullable ? '($template ?? 0).toDouble()' : '$template.toDouble()', 'toDouble');
    }
    return null;
  }

  /// Types whose `toString()` is what a user wants to show.
  static bool _hasMeaningfulText(DartType type) {
    if (type.isDartCoreNum || type.isDartCoreInt || type.isDartCoreDouble) return true;
    if (type is! InterfaceType) return false;
    if (type.element is EnumElement) return true;
    return type.element.library.uri.toString() == 'dart:core' &&
        const <String>{'DateTime', 'Duration', 'BigInt', 'Uri'}.contains(type.element.name);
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
/// matches before conversions within a group. Expansion only follows members
/// from which a matching value is reachable, so it can go into any type
/// (theme, media query, package models) without exploding.
class BindingCandidateCollector {
  BindingCandidateCollector(this.scope, this.target, {this.maxDepth = 3, this.limit = 500, this.isContainer});

  final BindingScope scope;
  final DartType target;

  /// Reactive state containers (their foreign members are plumbing).
  final bool Function(DartType type)? isContainer;
  final int maxDepth;
  final int limit;
  final Map<String, bool> _reachable = <String, bool>{};

  (String, String?)? _adapt(String template, DartType type, bool nullable, bool conversions) {
    final (String, String?)? adapted = BindingConversions.adapt(template, type, nullable, target, scope.typeSystem);
    if (adapted == null || conversions) return adapted;
    final String? kind = adapted.$2;
    return kind == null || kind == 'default' ? adapted : null;
  }

  /// A matching value is [type] itself or reachable within [depth] members.
  bool _canReach(DartType type, bool nullable, int depth, bool conversions, [bool core = true]) {
    if (_adapt('x', type, nullable, conversions) != null) return true;
    if (depth <= 0) return false;
    final String key = '${type.getDisplayString()}|$nullable|$depth|$conversions|$core';
    final bool? known = _reachable[key];
    if (known != null) return known;
    _reachable[key] = false; // cycle guard
    final bool memberNullable = nullable || FlutterTypes.isNullable(type);
    final bool result = MemberPaths.of(type, scope, isContainer: isContainer, core: core).any(
      ((String, DartType) m) => _canReach(m.$2, memberNullable, depth - 1, conversions, core),
    );
    return _reachable[key] = result;
  }

  List<BindingCandidate> collect(Iterable<ValueSource> sources) {
    final List<BindingCandidate> found = <BindingCandidate>[];
    final Set<String> seen = <String>{};
    void visit(ValueSource root, String template, String label, DartType type, bool nullableReceiver, int depth) {
      final int limitDepth = root.maxDepth ?? maxDepth;
      if (found.length >= limit || !_canReach(type, nullableReceiver, limitDepth - depth, root.conversions, root.coreMembers)) return;
      final (String, String?)? adapted = _adapt(template, type, nullableReceiver, root.conversions);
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
      if (depth >= limitDepth) return;
      final bool nullable = nullableReceiver || FlutterTypes.isNullable(type);
      final String access = nullable ? '?.' : '.';
      for (final (String name, DartType memberType) in MemberPaths.of(type, scope, isContainer: isContainer, core: root.coreMembers)) {
        visit(root, '$template$access$name', '$label$access$name', memberType, nullable, depth + 1);
      }
    }

    final Map<String, int> groupOrder = <String, int>{};
    for (final ValueSource source in sources) {
      groupOrder.putIfAbsent(source.group, () => groupOrder.length);
      visit(source, source.template, source.label, source.type, source.nullable, 0);
    }
    int rank(BindingCandidate c) => groupOrder[c.group]! * 2 + (c.conversion == null ? 0 : 1);
    final Map<BindingCandidate, int> index = <BindingCandidate, int>{
      for (int i = 0; i < found.length; i++) found[i]: i,
    };
    // List.sort is not stable: sort by (rank, original index).
    return List<BindingCandidate>.of(found)
      ..sort((BindingCandidate a, BindingCandidate b) {
        final int byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : index[a]!.compareTo(index[b]!);
      });
  }
}
