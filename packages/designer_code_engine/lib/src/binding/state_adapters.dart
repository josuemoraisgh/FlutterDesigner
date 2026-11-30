import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import '../project/project_info.dart';
import 'binding_model.dart';
import 'binding_scope.dart';
import 'project_symbols.dart';

/// Integration with one state-management approach (§32): where reactive
/// values come from and which calls change state, generated as the plain
/// Dart that approach's documentation shows. No designer runtime, no
/// wrapper library: the output is the code a developer would write.
///
/// New approaches (GetX, MobX, signals…) are new adapters registered in
/// [StateManagementAdapters.standard], without touching existing ones.
abstract class StateManagementAdapter implements BindingSourceProvider, EventActionProvider {
  const StateManagementAdapter();

  /// Stable id (`provider`, `riverpod`…).
  String get id;

  /// Whether the project uses this approach (by its dependencies).
  bool isUsedBy(ProjectInfo project);

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) => const <ValueSource>[];

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) => const <StateAction>[];
}

/// The adapters for a project.
abstract final class StateManagementAdapters {
  static const List<StateManagementAdapter> all = <StateManagementAdapter>[
    SetStateAdapter(),
    ValueListenableAdapter(),
    ProviderAdapter(),
    BlocAdapter(),
    RiverpodAdapter(),
  ];

  static List<StateManagementAdapter> standard(ProjectInfo project) =>
      <StateManagementAdapter>[for (final StateManagementAdapter a in all) if (a.isUsedBy(project)) a];
}

/// Values every Dart scope offers: locals, builder/loop variables, members
/// of the enclosing class, `widget.*` of a `State`, top-level variables.
class ScopeValueSources implements BindingSourceProvider {
  const ScopeValueSources();

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final bool isState = scope.stateWidgetType != null;
    for (final ScopeValue value in scope.values) {
      if (_isHandleOrSource(value.type)) continue;
      yield switch (value.origin) {
        ValueOrigin.local => ValueSource(template: value.expression, label: value.expression, type: value.type, group: 'Local'),
        ValueOrigin.member => ValueSource(
          template: value.expression,
          label: value.expression,
          type: value.type,
          group: isState ? 'State' : 'Widget fields',
          note: isState ? 'Updates when setState() runs.' : null,
        ),
        ValueOrigin.widget => ValueSource(template: value.expression, label: value.expression, type: value.type, group: 'Widget'),
        ValueOrigin.library => ValueSource(
          template: value.expression,
          label: value.expression,
          type: value.type,
          group: 'Library',
          reactive: false,
          note: 'Top-level value: changes do not rebuild the widget.',
        ),
      };
    }
  }

  /// Handles and reactive sources other adapters present properly.
  static bool _isHandleOrSource(DartType type) =>
      FlutterTypes.isSubtypeOf(type, FlutterTypes.buildContext) ||
      FlutterTypes.isSubtypeOf(type, FlutterTypes.valueListenable) ||
      FlutterTypes.isSubtypeOf(type, RiverpodAdapter.widgetRef) ||
      FlutterTypes.isSubtypeOf(type, RiverpodAdapter.providerListenable);
}

/// `setState` in a `State` class: toggle / increment / assign its fields.
class SetStateAdapter extends StateManagementAdapter {
  const SetStateAdapter();

  @override
  String get id => 'setState';

  @override
  bool isUsedBy(ProjectInfo project) => true;

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final InterfaceElement? cls = scope.enclosingClass;
    if (cls == null || scope.isStatic || scope.stateWidgetType == null) return;
    for (final FieldElement field in cls.fields) {
      final String? name = field.name;
      if (name == null || field.isStatic || field.isFinal || field.isConst || !field.isOriginDeclaration) continue;
      final DartType type = field.type;
      if (type.isDartCoreBool) {
        yield StateAction(id: 'setState:toggle:$name', label: 'Toggle $name', group: 'setState', template: 'setState(() => $name = !$name)');
      }
      if (type.isDartCoreInt || type.isDartCoreDouble || type.isDartCoreNum) {
        yield StateAction(id: 'setState:inc:$name', label: 'Increment $name', group: 'setState', template: 'setState(() => $name++)');
        yield StateAction(id: 'setState:dec:$name', label: 'Decrement $name', group: 'setState', template: 'setState(() => $name--)');
      }
      yield StateAction(
        id: 'setState:set:$name',
        label: 'Set $name',
        group: 'setState',
        template: 'setState(() => $name = @arg{value})',
        arguments: <ActionArgument>[ActionArgument('value', type.getDisplayString())],
      );
    }
  }
}

/// `ValueNotifier` / `ValueListenable`: bound through
/// `ValueListenableBuilder` (so the widget rebuilds), changed with `.value`.
class ValueListenableAdapter extends StateManagementAdapter {
  const ValueListenableAdapter();

  @override
  String get id => 'valueNotifier';

  @override
  bool isUsedBy(ProjectInfo project) => true;

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    for (final ScopeValue value in scope.values) {
      final InterfaceType? listenable = FlutterTypes.asSupertype(value.type, FlutterTypes.valueListenable);
      if (listenable == null || listenable.typeArguments.isEmpty) continue;
      if (_alreadyListening(scope, value.expression)) continue;
      final String variable = scope.freshName('value');
      yield ValueSource(
        template: variable,
        label: '${value.expression}.value',
        type: listenable.typeArguments.first,
        group: 'ValueNotifier',
        note: 'Wraps the widget in ValueListenableBuilder so it rebuilds on change.',
        wrap: ReactiveWrap(listenable: value.expression, variable: variable),
      );
    }
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    for (final ScopeValue value in environment.scope.values) {
      final InterfaceType? notifier = FlutterTypes.asSupertype(value.type, FlutterTypes.valueNotifier);
      if (notifier == null || notifier.typeArguments.isEmpty) continue;
      final String n = value.expression;
      final DartType type = notifier.typeArguments.first;
      if (type.isDartCoreBool) {
        yield StateAction(id: 'valueNotifier:toggle:$n', label: 'Toggle $n', group: 'ValueNotifier', template: '$n.value = !$n.value');
      }
      if (type.isDartCoreInt || type.isDartCoreDouble || type.isDartCoreNum) {
        yield StateAction(id: 'valueNotifier:inc:$n', label: 'Increment $n', group: 'ValueNotifier', template: '$n.value++');
        yield StateAction(id: 'valueNotifier:dec:$n', label: 'Decrement $n', group: 'ValueNotifier', template: '$n.value--');
      }
      yield StateAction(
        id: 'valueNotifier:set:$n',
        label: 'Set $n',
        group: 'ValueNotifier',
        template: '$n.value = @arg{value}',
        arguments: <ActionArgument>[ActionArgument('value', type.getDisplayString())],
      );
    }
  }

  /// The position is already inside `ValueListenableBuilder(valueListenable: [expression], builder: …)`.
  static bool _alreadyListening(BindingScope scope, String expression) {
    for (final AstNode ancestor in scope.ancestors) {
      if (ancestor is! InstanceCreationExpression || ancestor.constructorName.type.name.lexeme != 'ValueListenableBuilder') continue;
      for (final Argument argument in ancestor.argumentList.arguments) {
        if (argument is NamedArgument &&
            argument.name.lexeme == 'valueListenable' &&
            argument.argumentExpression.toSource() == expression) {
          return true;
        }
      }
    }
    return false;
  }
}

/// package:provider — `context.watch<T>()` to bind, `context.read<T>()` to
/// call methods, for the project's `ChangeNotifier`s.
class ProviderAdapter extends StateManagementAdapter {
  const ProviderAdapter();

  static const String _import = 'package:provider/provider.dart';

  @override
  String get id => 'provider';

  @override
  bool isUsedBy(ProjectInfo project) => project.dependsOn('provider');

  Iterable<InterfaceElement> _models(ProjectSymbols symbols) => symbols.classes.where(
    (InterfaceElement c) => c is ClassElement && !c.isAbstract && FlutterTypes.isSubtypeOf(c.thisType, FlutterTypes.changeNotifier),
  );

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final String? context = environment.scope.buildContext;
    if (context == null) return;
    for (final InterfaceElement model in _models(environment.symbols)) {
      yield ValueSource(
        template: '@use{WatchContext|$_import}$context.watch<${_ref(model)}>()',
        label: '$context.watch<${model.name}>()',
        type: model.thisType,
        group: 'Provider',
      );
    }
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final String? context = environment.scope.buildContext;
    if (context == null) return;
    for (final InterfaceElement model in _models(environment.symbols)) {
      for (final MethodElement method in ProjectMethods.callable(model.thisType, environment.scope)) {
        final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
        yield StateAction(
          id: 'provider:${model.name}.${method.name}',
          label: '${model.name}.${method.name}()',
          group: 'Provider',
          template: '@use{ReadContext|$_import}$context.read<${_ref(model)}>().$call',
          arguments: arguments,
        );
      }
    }
  }
}

/// package:flutter_bloc — `context.watch<C>().state` to bind; Cubit methods
/// and `bloc.add(Event())` as actions.
class BlocAdapter extends StateManagementAdapter {
  const BlocAdapter();

  static const ClassRef blocBase = ClassRef.inPackage('bloc', 'BlocBase');
  static const ClassRef bloc = ClassRef.inPackage('bloc', 'Bloc');
  static const String _import = 'package:flutter_bloc/flutter_bloc.dart';

  @override
  String get id => 'bloc';

  @override
  bool isUsedBy(ProjectInfo project) => project.dependsOn('flutter_bloc');

  Iterable<InterfaceElement> _blocs(ProjectSymbols symbols) => symbols.classes.where(
    (InterfaceElement c) => c is ClassElement && !c.isAbstract && FlutterTypes.isSubtypeOf(c.thisType, blocBase),
  );

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final String? context = environment.scope.buildContext;
    if (context == null) return;
    for (final InterfaceElement element in _blocs(environment.symbols)) {
      final InterfaceType? base = FlutterTypes.asSupertype(element.thisType, blocBase);
      if (base == null || base.typeArguments.isEmpty) continue;
      yield ValueSource(
        template: '@use{WatchContext|$_import}$context.watch<${_ref(element)}>().state',
        label: '$context.watch<${element.name}>().state',
        type: base.typeArguments.first,
        group: 'Bloc',
      );
    }
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final String? context = scope.buildContext;
    if (context == null) return;
    for (final InterfaceElement element in _blocs(environment.symbols)) {
      final String read = '@use{ReadContext|$_import}$context.read<${_ref(element)}>()';
      final InterfaceType? asBloc = FlutterTypes.asSupertype(element.thisType, bloc);
      if (asBloc != null && asBloc.typeArguments.isNotEmpty) {
        final DartType event = asBloc.typeArguments.first;
        if (event is! InterfaceType) continue;
        for (final InterfaceElement candidate in environment.symbols.classes) {
          if (candidate is! ClassElement || candidate.isAbstract) continue;
          if (candidate != event.element && !candidate.allSupertypes.any((InterfaceType t) => t.element == event.element)) continue;
          final ConstructorElement? constructor = candidate.unnamedConstructor;
          if (constructor == null) continue;
          final (String args, List<ActionArgument> arguments) = ProjectMethods.arguments(constructor.formalParameters);
          final String created = '${constructor.isConst && arguments.isEmpty ? 'const ' : ''}${_ref(candidate)}($args)';
          yield StateAction(
            id: 'bloc:${element.name}.add:${candidate.name}',
            label: '${element.name}.add(${candidate.name}())',
            group: 'Bloc',
            template: '$read.add($created)',
            arguments: arguments,
          );
        }
        continue;
      }
      for (final MethodElement method in ProjectMethods.callable(element.thisType, scope)) {
        final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
        yield StateAction(
          id: 'bloc:${element.name}.${method.name}',
          label: '${element.name}.${method.name}()',
          group: 'Bloc',
          template: '$read.$call',
          arguments: arguments,
        );
      }
    }
  }
}

/// Riverpod — `ref.watch(provider)` to bind; notifier methods
/// (`ref.read(p.notifier).m()`) and `ref.invalidate(p)` as actions. Needs a
/// `WidgetRef` in scope (ConsumerWidget, ConsumerState, Consumer builder).
class RiverpodAdapter extends StateManagementAdapter {
  const RiverpodAdapter();

  static const ClassRef widgetRef = ClassRef.inPackage('flutter_riverpod', 'WidgetRef');
  static const ClassRef providerListenable = ClassRef.inPackage('riverpod', 'ProviderListenable');

  @override
  String get id => 'riverpod';

  @override
  bool isUsedBy(ProjectInfo project) => project.dependsOn('flutter_riverpod') || project.dependsOn('hooks_riverpod');

  Iterable<(TopLevelVariableElement, DartType)> _providers(ProjectSymbols symbols) sync* {
    for (final TopLevelVariableElement variable in symbols.variables) {
      final InterfaceType? listenable = FlutterTypes.asSupertype(variable.type, providerListenable);
      if (listenable == null || listenable.typeArguments.isEmpty || variable.name == null) continue;
      yield (variable, listenable.typeArguments.first);
    }
  }

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final String? ref = environment.scope.handle(widgetRef);
    if (ref == null) return;
    for (final (TopLevelVariableElement provider, DartType value) in _providers(environment.symbols)) {
      yield ValueSource(
        template: '$ref.watch(${_ref(provider)})',
        label: '$ref.watch(${provider.name})',
        type: value,
        group: 'Riverpod',
      );
    }
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final String? ref = scope.handle(widgetRef);
    if (ref == null) return;
    for (final (TopLevelVariableElement provider, DartType _) in _providers(environment.symbols)) {
      final DartType type = provider.type;
      final GetterElement? notifierGetter = type is InterfaceType ? type.lookUpGetter('notifier', scope.library) : null;
      final DartType? refreshable = notifierGetter?.returnType;
      final DartType? notifier = refreshable is InterfaceType && refreshable.typeArguments.isNotEmpty
          ? refreshable.typeArguments.first
          : refreshable;
      if (notifier is InterfaceType && scope.isProjectElement(notifier.element)) {
        for (final MethodElement method in ProjectMethods.callable(notifier, scope)) {
          final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
          yield StateAction(
            id: 'riverpod:${provider.name}.${method.name}',
            label: '${provider.name}.notifier.${method.name}()',
            group: 'Riverpod',
            template: '$ref.read(${_ref(provider)}.notifier).$call',
            arguments: arguments,
          );
        }
      }
      yield StateAction(
        id: 'riverpod:${provider.name}:invalidate',
        label: 'Refresh ${provider.name}',
        group: 'Riverpod',
        template: '$ref.invalidate(${_ref(provider)})',
      );
    }
  }
}

/// `@{Name|import}` placeholder for a project declaration.
String _ref(Element element) => '@{${element.name}|${ProjectSymbols.importOf(element)}}';

/// Project methods callable from an event handler.
abstract final class ProjectMethods {
  /// Public instance methods declared by the project in [type]'s hierarchy,
  /// except overrides of framework members (`dispose`, `close`, `onChange`…).
  static Iterable<MethodElement> callable(InterfaceType type, BindingScope scope) sync* {
    final Set<String> seen = <String>{};
    for (final InterfaceType t in <InterfaceType>[type, ...type.allSupertypes]) {
      if (!scope.isProjectElement(t.element)) continue;
      for (final MethodElement method in t.methods) {
        final String? name = method.name;
        if (name == null || method.isStatic || method.isOperator || name.startsWith('_') || !seen.add(name)) continue;
        if (_overridesFramework(type, name, scope)) continue;
        yield method;
      }
    }
  }

  static bool _overridesFramework(InterfaceType type, String name, BindingScope scope) {
    for (final InterfaceType t in type.allSupertypes) {
      if (scope.isProjectElement(t.element)) continue;
      if (t.getMethod(name) != null) return true;
    }
    return false;
  }

  /// `name(@arg{a}, b: @arg{b})` with the required parameters as arguments.
  static (String, List<ActionArgument>) invocation(MethodElement method) {
    final (String args, List<ActionArgument> arguments) = ProjectMethods.arguments(method.formalParameters);
    return ('${method.name}($args)', arguments);
  }

  static (String, List<ActionArgument>) arguments(List<FormalParameterElement> parameters) {
    final List<String> parts = <String>[];
    final List<ActionArgument> arguments = <ActionArgument>[];
    int i = 0;
    for (final FormalParameterElement p in parameters) {
      if (!p.isRequired) continue;
      final String name = p.name ?? 'arg${i++}';
      arguments.add(ActionArgument(name, p.type.getDisplayString()));
      parts.add(p.isNamed ? '$name: @arg{$name}' : '@arg{$name}');
    }
    return (parts.join(', '), arguments);
  }
}
