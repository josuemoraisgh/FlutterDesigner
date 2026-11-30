import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../../analysis/flutter_types.dart';
import '../../edits/name_qualifier.dart';
import '../../registry/template_builder.dart';
import '../binding_model.dart';
import '../binding_scope.dart';
import '../project_symbols.dart';
import '../provided_types.dart';
import '../state_actions.dart';
import 'package_graph.dart';
import 'state_apis.dart';

/// How a value is made to rebuild the widget, decided from its type only:
/// a dependency's tracking wrapper related to the value's package (MobX
/// `Observer`, GetX `Obx`, `SignalBuilder`…), else the SDK builders
/// (`ListenableBuilder`, `StreamBuilder`, `FutureBuilder`).
class Reactivity {
  Reactivity(this.apis, this.graph);

  final StateApis apis;
  final PackageGraph graph;

  static const ClassRef listenable = ClassRef.movable(
    'package:flutter/src/foundation/change_notifier.dart',
    'Listenable',
    alsoIn: <String>['package:listen/'],
  );
  static const ClassRef stream = ClassRef('dart:async', 'Stream');
  static const ClassRef future = ClassRef('dart:async', 'Future');

  /// Third-party packages of [type] and its supertypes.
  Set<String> packagesOf(DartType type) {
    if (type is! InterfaceType) return const <String>{};
    return <String>{
      for (final InterfaceType t in <InterfaceType>[type, ...type.allSupertypes])
        if (PackageGraph.packageOf(t.element) case final String p when graph.isThirdParty(p)) p,
    };
  }

  TrackingWrapper? trackerFor(DartType type) {
    final Set<String> packages = packagesOf(type);
    if (packages.isEmpty) return null;
    for (final TrackingWrapper w in apis.wrappers) {
      for (final String p in packages) {
        if (w.package == p || graph.dependenciesOf(w.package).contains(p)) return w;
      }
    }
    return null;
  }

  bool isStateObject(DartType type) =>
      trackerFor(type) != null ||
      FlutterTypes.isSubtypeOf(type, listenable) ||
      FlutterTypes.isSubtypeOf(type, stream) ||
      FlutterTypes.isSubtypeOf(type, future);

  /// A source for [expr] (of [type]) that rebuilds, or null when the type
  /// has no reactive form. [reactive]: the expression already subscribes
  /// (a `watch`-style lookup), so only a tracking wrapper may be added.
  ValueSource? source(DartType type, String expr, BindingScope scope, {required String group, bool reactive = false}) {
    final String display = TemplateRenderer.display(expr);
    final TrackingWrapper? tracker = trackerFor(type);
    if (tracker != null) {
      return ValueSource(
        template: expr,
        label: display,
        type: type,
        group: tracker.package,
        note: 'Wrapped in ${tracker.widget} so it rebuilds.',
        wrap: _inside(scope, tracker.widget, null) ? null : ReactiveWrap(template: tracker.template, subject: display, widget: tracker.widget),
      );
    }
    if (reactive) return ValueSource(template: expr, label: display, type: type, group: group);
    if (FlutterTypes.isSubtypeOf(type, listenable)) {
      final bool inside = _inside(scope, 'ListenableBuilder', display) ||
          _inside(scope, 'ValueListenableBuilder', display) ||
          _inside(scope, 'AnimatedBuilder', display);
      return ValueSource(
        template: expr,
        label: display,
        type: type,
        group: group,
        note: 'Wrapped in ListenableBuilder so it rebuilds.',
        wrap: inside
            ? null
            : ReactiveWrap(
                template: '@{ListenableBuilder|flutter:widgets}(listenable: $expr, builder: (context, _) => \$child)',
                subject: display,
                widget: 'ListenableBuilder',
              ),
      );
    }
    for (final (ClassRef ref, String builder, String argument) in const <(ClassRef, String, String)>[
      (stream, 'StreamBuilder', 'stream'),
      (future, 'FutureBuilder', 'future'),
    ]) {
      final InterfaceType? match = FlutterTypes.asSupertype(type, ref);
      if (match == null || match.typeArguments.isEmpty) continue;
      final String snapshot = scope.freshName('snapshot');
      return ValueSource(
        template: '$snapshot.data',
        label: '$display › data',
        type: match.typeArguments.first,
        nullable: true,
        group: group,
        note: 'Wrapped in $builder.',
        wrap: ReactiveWrap(
          template: '@{$builder|flutter:widgets}($argument: $expr, builder: (context, $snapshot) => \$child)',
          subject: display,
          widget: builder,
        ),
      );
    }
    return null;
  }

  /// Already inside a [widget] (listening to [subject], when given).
  static bool _inside(BindingScope scope, String widget, String? subject) {
    for (final AstNode ancestor in scope.ancestors) {
      if (ancestor is! InstanceCreationExpression || ancestor.constructorName.type.name.lexeme != widget) continue;
      if (subject == null) return true;
      if (ancestor.argumentList.arguments.any((Argument a) => (a is NamedArgument ? a.argumentExpression : a as Expression).toSource() == subject)) {
        return true;
      }
    }
    return false;
  }
}

/// State management inferred from the project's dependencies by the shape
/// of their APIs — no package is known in advance:
///  * types the app registers (`ProvidedTypes`) × lookups of related
///    packages (`context.watch<T>()`, `inject<T>()`, `GetIt.I.get<T>()`);
///  * key lookups on handles in scope (`ref.watch(counterProvider)`);
///  * state objects in scope, project globals and project singletons, made
///    reactive by [Reactivity];
///  * their methods (including package methods taking project types, with
///    one action per concrete subtype: `bloc.add(Added())`) and `value`
///    mutations as event actions.
class InferredState implements BindingSourceProvider, EventActionProvider {
  const InferredState();

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final Reactivity reactivity = environment.reactivity!;
    for (final _Lookup lookup in _typeLookups(environment, forBinding: true)) {
      yield reactivity.source(lookup.type, lookup.expr, scope, group: lookup.package, reactive: lookup.reactive) ??
          ValueSource(
            template: lookup.expr,
            label: TemplateRenderer.display(lookup.expr),
            type: lookup.type,
            group: lookup.package,
            reactive: lookup.reactive,
            note: lookup.reactive ? null : 'Read once: does not rebuild when it changes.',
          );
    }
    for (final _Lookup lookup in _keyLookups(environment, forBinding: true)) {
      yield reactivity.source(lookup.type, lookup.expr, scope, group: lookup.package, reactive: lookup.reactive) ??
          ValueSource(template: lookup.expr, label: TemplateRenderer.display(lookup.expr), type: lookup.type, group: lookup.package, reactive: lookup.reactive);
    }
    for (final _StateObject object in _stateObjects(environment)) {
      final ValueSource? source = reactivity.source(object.type, object.expr, scope, group: object.group);
      if (source != null) {
        yield source;
      } else if (object.singleton) {
        yield ValueSource(
          template: object.expr,
          label: TemplateRenderer.display(object.expr),
          type: object.type,
          group: object.group,
          reactive: false,
          note: 'Singleton: changes do not rebuild the widget.',
        );
      }
    }
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    for (final _Lookup lookup in <_Lookup>[
      ..._typeLookups(environment, forBinding: false),
      ..._keyLookups(environment, forBinding: false),
    ]) {
      yield* _objectActions(environment, lookup.expr, lookup.subject, lookup.type, lookup.package);
    }
    for (final _StateObject object in _stateObjects(environment)) {
      yield* _objectActions(environment, object.expr, TemplateRenderer.display(object.expr), object.type, object.group);
    }
    // Key actions: `ref.invalidate(counterProvider)`.
    for (final ScopeValue handle in scope.values) {
      for (final KeyLookup key in environment.apis.keyLookups) {
        if (key.returnsValue || !FlutterTypes.isSubtypeOf(handle.type, _refOf(key.handle))) continue;
        for (final _Key k in _keysOf(key.key, environment, members: false)) {
          yield StateAction(
            id: '${key.package}:${k.display}.${key.method}',
            label: '${handle.expression}.${key.method}(${k.display})',
            group: key.package,
            template: '${handle.expression}.${key.method}(${k.expr})',
          );
        }
      }
    }
  }

  Iterable<StateAction> _objectActions(BindingEnvironment environment, String receiver, String subject, DartType type, String group) sync* {
    if (type is! InterfaceType) return;
    final BindingScope scope = environment.scope;
    final String access = FlutterTypes.isNullable(type) ? '?.' : '.';
    for (final MethodCall call in MethodCalls.of(type, scope, environment.symbols)) {
      yield StateAction(
        id: '$group:$subject.${call.id}',
        label: '$subject.${call.label}',
        group: group,
        template: '$receiver$access${call.template}',
        arguments: call.arguments,
      );
    }
    final SetterElement? setter = type.lookUpSetter('value', scope.library);
    final DartType? valueType = setter?.formalParameters.firstOrNull?.type;
    if (valueType != null && !setter!.metadata.hasProtected) {
      yield* Mutations.of(target: '$receiver.value', name: subject, type: valueType, idPrefix: group, group: group);
    }
  }

  /// Registered types × lookups of related packages.
  Iterable<_Lookup> _typeLookups(BindingEnvironment environment, {required bool forBinding}) sync* {
    final String? context = environment.scope.buildContext;
    final StateApis apis = environment.apis;
    final Map<String, Set<String>> registrationLibraries = ProvidedTypes.registrationLibraries[environment.provided] ?? const <String, Set<String>>{};
    final Set<String> seen = <String>{};
    for (final MapEntry<String, List<InterfaceType>> entry in environment.provided.entries) {
      if (entry.key.contains('/')) continue; // per-class keys are for recipes
      final String registeredBy = entry.key;
      for (final InterfaceType type in entry.value) {
        final List<TypeLookup> related = <TypeLookup>[
          if (context != null) ...apis.contextLookups,
          ...apis.globalLookups,
        ].where((TypeLookup l) => environment.graph!.related(l.package, registeredBy)).toList();
        // APIs declared together belong together: a type registered through
        // `Scoped.add` is read with the lookups of that same library.
        final Set<String> apiLibraries = registrationLibraries[ProvidedTypes.keyOf(type)] ?? const <String>{};
        final List<TypeLookup> sameLibrary = <TypeLookup>[for (final TypeLookup l in related) if (apiLibraries.contains(l.library)) l];
        final List<TypeLookup> candidates = sameLibrary.isNotEmpty ? sameLibrary : related;
        final TypeLookup? lookup = _pick(candidates, forBinding: forBinding, reactive: (TypeLookup l) => l.reactive, name: (TypeLookup l) => l.name);
        if (lookup == null) continue;
        final String expr = lookup.template.replaceAll('{T}', _typePlaceholder(type.element)).replaceAll('{context}', context ?? 'context');
        if (!seen.add(expr)) continue;
        yield _Lookup(expr: expr, subject: type.element.name!, type: type, package: lookup.package, reactive: lookup.reactive);
      }
    }
  }

  /// `handle.watch(key)` (binding: reactive lookups only) and
  /// `handle.read(key.notifier)` (actions: the best non-reactive lookup
  /// accepting each key) for handles in scope.
  Iterable<_Lookup> _keyLookups(BindingEnvironment environment, {required bool forBinding}) sync* {
    for (final ScopeValue handle in environment.scope.values) {
      final List<KeyLookup> lookups = <KeyLookup>[
        for (final KeyLookup key in environment.apis.keyLookups)
          if (key.returnsValue && FlutterTypes.isSubtypeOf(handle.type, _refOf(key.handle)) && (!forBinding || key.reactive)) key,
      ];
      if (lookups.isEmpty) continue;
      final Map<String, _Key> keys = <String, _Key>{
        for (final KeyLookup lookup in lookups)
          for (final _Key k in _keysOf(lookup.key, environment, members: true)) k.expr: k,
      };
      for (final _Key k in keys.values) {
        final List<KeyLookup> accepting = <KeyLookup>[
          for (final KeyLookup l in lookups)
            if (FlutterTypes.asSupertype(k.type, _refOf(l.key)) case final InterfaceType asKey when asKey.typeArguments.length > l.valueIndex) l,
        ];
        final KeyLookup? lookup = _pick(accepting, forBinding: forBinding, reactive: (KeyLookup l) => l.reactive, name: (KeyLookup l) => l.method);
        if (lookup == null) continue;
        final InterfaceType asKey = FlutterTypes.asSupertype(k.type, _refOf(lookup.key))!;
        yield _Lookup(
          expr: '${handle.expression}.${lookup.method}(${k.expr})',
          subject: k.display,
          type: asKey.typeArguments[lookup.valueIndex],
          package: lookup.package,
          reactive: lookup.reactive,
        );
      }
    }
  }

  /// Values usable as keys of [keyClass]: project top-level variables
  /// (`counterProvider`), their getters (`counterProvider.notifier`) and
  /// values in scope.
  Iterable<_Key> _keysOf(InterfaceElement keyClass, BindingEnvironment environment, {required bool members}) sync* {
    final ClassRef ref = _refOf(keyClass);
    for (final TopLevelVariableElement v in environment.symbols.variables) {
      final DartType type = v.type;
      if (v.name == null || type is! InterfaceType) continue;
      final String placeholder = _placeholder(v);
      if (FlutterTypes.isSubtypeOf(type, ref)) yield _Key(placeholder, v.name!, type);
      if (!members) continue;
      final Set<String> seen = <String>{};
      for (final InterfaceType owner in <InterfaceType>[type, ...type.allSupertypes]) {
        for (final GetterElement g in owner.getters) {
          final DartType t = g.returnType;
          if (g.isStatic || g.name == null || g.name!.startsWith('_') || !seen.add(g.name!)) continue;
          if (t is! InterfaceType || g.metadata.hasDeprecated || g.metadata.hasInternal || !FlutterTypes.isSubtypeOf(t, ref)) continue;
          // A more general view of the key itself (`provider.origin`) adds nothing.
          if (environment.scope.typeSystem.isSubtypeOf(type, t)) continue;
          // Only members leading to state (`.notifier` → the app's notifier,
          // `.future` → a Future), not metadata such as `.exists`.
          final InterfaceType asKey = FlutterTypes.asSupertype(t, ref)!;
          final bool leadsToState = asKey.typeArguments.any(
            (DartType a) => a is InterfaceType && (environment.scope.isProjectElement(a.element) || environment.reactivity!.isStateObject(a)),
          );
          if (!leadsToState) continue;
          yield _Key('$placeholder.${g.name}', '${v.name}.${g.name}', t);
        }
      }
    }
    for (final ScopeValue value in environment.scope.values) {
      final DartType type = value.type;
      if (type is InterfaceType && FlutterTypes.isSubtypeOf(type, ref)) yield _Key(value.expression, value.expression, type);
    }
  }

  /// State objects not reached through a lookup: values in scope, project
  /// top-level variables and project singletons (`AppStore.instance`).
  Iterable<_StateObject> _stateObjects(BindingEnvironment environment) sync* {
    final Reactivity reactivity = environment.reactivity!;
    final BindingScope scope = environment.scope;
    final Set<String> inScope = <String>{};
    for (final ScopeValue value in scope.values) {
      inScope.add(value.expression);
      if (reactivity.isStateObject(value.type)) yield _StateObject(value.expression, value.type, _groupOf(reactivity, value.type));
    }
    for (final TopLevelVariableElement v in environment.symbols.variables) {
      if (v.name == null || inScope.contains(v.name) || !reactivity.isStateObject(v.type)) continue;
      yield _StateObject(_placeholder(v), v.type, _groupOf(reactivity, v.type));
    }
    for (final InterfaceElement cls in environment.symbols.classes) {
      for (final GetterElement g in cls.getters) {
        final DartType t = g.returnType;
        if (!g.isStatic || g.name == null || g.name!.startsWith('_') || t is! InterfaceType || t.element != cls) continue;
        yield _StateObject('${_typePlaceholder(cls)}.${g.name}', t, 'Project', singleton: true);
      }
    }
  }

  static String _groupOf(Reactivity reactivity, DartType type) {
    final TrackingWrapper? tracker = reactivity.trackerFor(type);
    if (tracker != null) return tracker.package;
    if (FlutterTypes.isSubtypeOf(type, Reactivity.listenable)) return 'Listenable';
    if (FlutterTypes.isSubtypeOf(type, Reactivity.stream)) return 'Stream';
    if (FlutterTypes.isSubtypeOf(type, Reactivity.future)) return 'Future';
    return 'State';
  }

  /// Reactive lookups bind; non-reactive ones act (`read`, `get`, `find`
  /// first). Falls back to whichever exists.
  static T? _pick<T>(List<T> lookups, {required bool forBinding, required bool Function(T) reactive, required String Function(T) name}) {
    if (lookups.isEmpty) return null;
    const List<String> preferred = <String>['watch', 'read', 'get', 'find', 'inject', 'call'];
    int rank(T l) {
      final int i = preferred.indexOf(name(l));
      return i < 0 ? preferred.length : i;
    }
    final List<T> sorted = List<T>.of(lookups)..sort((T a, T b) => rank(a).compareTo(rank(b)));
    for (final T l in sorted) {
      if (reactive(l) == forBinding) return l;
    }
    return sorted.first;
  }

  static ClassRef _refOf(InterfaceElement element) => ClassRef(element.library.uri.toString(), element.name!);

  static String _typePlaceholder(InterfaceElement element) =>
      '@{${element.name}|${LibraryFamilyResolver.publicLibraryFor(element.library.uri.toString())}}';

  static String _placeholder(TopLevelVariableElement v) => '@{${v.name}|${ProjectSymbols.importOf(v)}}';
}

class _Lookup {
  const _Lookup({required this.expr, required this.subject, required this.type, required this.package, required this.reactive});

  final String expr;
  final String subject;
  final DartType type;
  final String package;
  final bool reactive;
}

class _Key {
  const _Key(this.expr, this.display, this.type);

  final String expr;
  final String display;
  final InterfaceType type;
}

class _StateObject {
  const _StateObject(this.expr, this.type, this.group, {this.singleton = false});

  final String expr;
  final DartType type;
  final String group;
  final bool singleton;
}

/// One way to call a method from an event handler.
class MethodCall {
  const MethodCall({required this.id, required this.label, required this.template, required this.arguments});

  final String id;
  final String label;
  final String template;
  final List<ActionArgument> arguments;
}

/// Methods of a state object worth calling: those the project declares,
/// plus dependency methods that take project types (`bloc.add(TodoEvent)`).
/// A parameter of an abstract or sealed project type becomes one call per
/// concrete subtype (`add(const TodosCleared())`).
abstract final class MethodCalls {
  static List<MethodCall> of(InterfaceType type, BindingScope scope, ProjectSymbols symbols) {
    final List<MethodCall> calls = <MethodCall>[];
    final Set<String> seen = <String>{};
    for (final MethodElement m in ProjectMethods.callable(type, scope)) {
      if (seen.add(m.name!)) calls.addAll(_variants(m, scope, symbols));
    }
    for (final InterfaceType t in <InterfaceType>[type, ...type.allSupertypes]) {
      if (scope.isProjectElement(t.element) || t.isDartCoreObject) continue;
      for (final MethodElement m in t.methods) {
        final String? name = m.name;
        if (name == null || m.isStatic || m.isOperator || name.startsWith('_') || seen.contains(name)) continue;
        if (m.metadata.hasProtected || m.metadata.hasVisibleForTesting || m.metadata.hasDeprecated || m.metadata.hasMustCallSuper) continue;
        if (_restrictedInHierarchy(type, name)) continue;
        final bool takesDomain = m.formalParameters.any((FormalParameterElement p) => p.isRequired && _isProjectType(p.type, scope));
        if (!takesDomain) continue;
        seen.add(name);
        calls.addAll(_variants(m, scope, symbols));
      }
    }
    return calls;
  }

  /// An override of a protected / test-only member is restricted too
  /// (Bloc overrides BlocBase's protected `emit` without the annotation).
  static bool _restrictedInHierarchy(InterfaceType type, String name) {
    for (final InterfaceType t in type.allSupertypes) {
      final MethodElement? m = t.getMethod(name);
      if (m != null && (m.metadata.hasProtected || m.metadata.hasVisibleForTesting)) return true;
    }
    return false;
  }

  static bool _isProjectType(DartType type, BindingScope scope) => type is InterfaceType && scope.isProjectElement(type.element);

  static List<MethodCall> _variants(MethodElement m, BindingScope scope, ProjectSymbols symbols) {
    final String name = m.name!;
    final List<FormalParameterElement> required = <FormalParameterElement>[for (final p in m.formalParameters) if (p.isRequired) p];
    final int abstractIndex = required.indexWhere((FormalParameterElement p) {
      final DartType t = p.type;
      return t is InterfaceType && scope.isProjectElement(t.element) && t.element is ClassElement && (t.element as ClassElement).isAbstract;
    });
    if (abstractIndex < 0 || required.length != 1) {
      final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(m);
      return <MethodCall>[MethodCall(id: name, label: '$name()', template: call, arguments: arguments)];
    }
    final InterfaceElement base = (required.single.type as InterfaceType).element;
    final String prefix = required.single.isNamed ? '${required.single.name}: ' : '';
    return <MethodCall>[
      for (final InterfaceElement sub in symbols.classes)
        if (sub is ClassElement && !sub.isAbstract && (sub == base || sub.allSupertypes.any((InterfaceType t) => t.element == base)))
          if (sub.unnamedConstructor case final ConstructorElement ctor)
            _creation(name, prefix, sub, ctor),
    ];
  }

  static MethodCall _creation(String method, String prefix, ClassElement sub, ConstructorElement ctor) {
    final (String args, List<ActionArgument> arguments) = ProjectMethods.arguments(ctor.formalParameters);
    final String created = '${ctor.isConst && arguments.isEmpty ? 'const ' : ''}@{${sub.name}|${ProjectSymbols.importOf(sub)}}($args)';
    return MethodCall(id: '$method(${sub.name})', label: '$method(${sub.name}())', template: '$method($prefix$created)', arguments: arguments);
  }
}
