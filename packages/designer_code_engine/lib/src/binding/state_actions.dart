import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import 'binding_model.dart';
import 'binding_scope.dart';

/// Values every Dart scope offers: locals, builder/loop variables, members
/// of the enclosing class, `widget.*` of a `State`, top-level variables.
/// Types presented by a recipe (with the wrapper that makes them rebuild)
/// or used as handles are left to them ([handled]).
class ScopeValueSources implements BindingSourceProvider {
  const ScopeValueSources({this.handled = _none, this.origins = const <ValueOrigin>{ValueOrigin.local, ValueOrigin.member, ValueOrigin.widget}});

  /// Types presented elsewhere (by a recipe) besides the environment's
  /// state objects.
  final bool Function(DartType type) handled;

  static bool _none(DartType type) => false;
  final Set<ValueOrigin> origins;

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final bool isState = scope.stateWidgetType != null;
    for (final ScopeValue value in scope.values) {
      if (!origins.contains(value.origin) || value.type is FunctionType) continue;
      if (FlutterTypes.isSubtypeOf(value.type, FlutterTypes.buildContext) || handled(value.type) || environment.isStateful(value.type)) continue;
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
}

/// Toggle / increment / decrement / set of an assignable target, the same
/// for `setState` fields, `ValueNotifier.value`, `signal.value`…
abstract final class Mutations {
  static Iterable<StateAction> of({
    required String target,
    required String name,
    required DartType type,
    required String idPrefix,
    required String group,
    String Function(String statement) wrap = _identity,
  }) sync* {
    if (type.isDartCoreBool) {
      yield StateAction(id: '$idPrefix:toggle:$name', label: 'Toggle $name', group: group, template: wrap('$target = !$target'));
    }
    if (type.isDartCoreInt || type.isDartCoreDouble || type.isDartCoreNum) {
      yield StateAction(id: '$idPrefix:inc:$name', label: 'Increment $name', group: group, template: wrap('$target++'));
      yield StateAction(id: '$idPrefix:dec:$name', label: 'Decrement $name', group: group, template: wrap('$target--'));
    }
    yield StateAction(
      id: '$idPrefix:set:$name',
      label: 'Set $name',
      group: group,
      template: wrap('$target = @arg{value}'),
      arguments: <ActionArgument>[ActionArgument('value', type.getDisplayString())],
    );
  }

  static String _identity(String statement) => statement;
}

/// `setState(() => …)` on the mutable fields of the enclosing `State`.
class SetStateActions implements EventActionProvider {
  const SetStateActions();

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final InterfaceElement? cls = scope.enclosingClass;
    if (cls == null || scope.isStatic || scope.stateWidgetType == null) return;
    for (final FieldElement field in cls.fields) {
      final String? name = field.name;
      if (name == null || field.isStatic || field.isFinal || field.isConst || !field.isOriginDeclaration) continue;
      yield* Mutations.of(
        target: name,
        name: name,
        type: field.type,
        idPrefix: 'setState',
        group: 'setState',
        wrap: (String statement) => 'setState(() => $statement)',
      );
    }
  }
}

/// Calls of function values in scope: callbacks the parent passed in
/// (`widget.onSave?.call()`), closures held in fields or locals.
class CallbackActions implements EventActionProvider {
  const CallbackActions();

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    for (final ScopeValue value in environment.scope.values) {
      final DartType type = value.type;
      if (type is! FunctionType) continue;
      final (String args, List<ActionArgument> arguments) = ProjectMethods.arguments(type.formalParameters);
      final String call = FlutterTypes.isNullable(type) ? '${value.expression}?.call($args)' : '${value.expression}($args)';
      yield StateAction(id: 'call:${value.expression}', label: 'Call ${value.expression}', group: 'Callbacks', template: call, arguments: arguments);
    }
  }
}

/// Methods a handler may call: the enclosing class's own methods
/// (`salvar()`), and methods of the objects in scope (`viewModel.enviar()`,
/// `nomeController.clear()`).
class MethodActions implements EventActionProvider {
  const MethodActions();

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final BindingScope scope = environment.scope;
    final InterfaceElement? cls = scope.enclosingClass;
    if (cls != null && !scope.isStatic) {
      final Set<String> seen = <String>{};
      for (final InterfaceType t in <InterfaceType>[cls.thisType, ...cls.thisType.allSupertypes]) {
        if (!scope.isProjectElement(t.element)) continue;
        for (final MethodElement method in t.methods) {
          final String? name = method.name;
          if (name == null || method.isStatic || method.isOperator || name == 'build' || !seen.add(name)) continue;
          if (name.startsWith('_') && t.element.library != scope.library) continue;
          if (ProjectMethods.overridesFramework(cls.thisType, name, scope)) continue;
          final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
          yield StateAction(id: 'method:$name', label: '$name()', group: 'Methods', template: call, arguments: arguments);
        }
      }
    }
    for (final ScopeValue value in scope.values) {
      final DartType type = value.type;
      if (type is! InterfaceType || FlutterTypes.isSubtypeOf(type, FlutterTypes.buildContext)) continue;
      final String access = FlutterTypes.isNullable(type) ? '?.' : '.';
      final Iterable<MethodElement> methods = scope.isProjectElement(type.element)
          ? ProjectMethods.callable(type, scope)
          : ProjectMethods.simple(type);
      for (final MethodElement method in methods) {
        final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
        yield StateAction(
          id: 'method:${value.expression}.${method.name}',
          label: '${value.expression}.${method.name}()',
          group: 'Methods',
          template: '${value.expression}$access$call',
          arguments: arguments,
        );
      }
    }
  }
}

/// Methods callable from an event handler.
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
        if (overridesFramework(type, name, scope)) continue;
        yield method;
      }
    }
  }

  /// For library types (`TextEditingController`, `ScaffoldState`…): public
  /// methods without required arguments returning `void`/`Future`, minus
  /// plumbing (lifecycle, listeners, debugging, protected members).
  static Iterable<MethodElement> simple(InterfaceType type) sync* {
    final Set<String> seen = <String>{};
    for (final InterfaceType t in <InterfaceType>[type, ...type.allSupertypes]) {
      if (t.isDartCoreObject) continue;
      for (final MethodElement method in t.methods) {
        final String? name = method.name;
        if (name == null || method.isStatic || method.isOperator || name.startsWith('_') || !seen.add(name)) continue;
        if (_plumbing.contains(name) || name.startsWith('debug')) continue;
        if (method.metadata.hasProtected || method.metadata.hasVisibleForTesting || method.metadata.hasMustCallSuper || method.metadata.hasDeprecated) {
          continue;
        }
        if (method.formalParameters.any((FormalParameterElement p) => p.isRequired)) continue;
        final DartType returns = method.returnType;
        if (returns is! VoidType && !returns.isDartAsyncFuture) continue;
        yield method;
      }
    }
  }

  static const Set<String> _plumbing = <String>{
    'dispose', 'toString', 'noSuchMethod', 'notifyListeners', 'addListener', 'removeListener',
    'initState', 'didChangeDependencies', 'deactivate', 'activate', 'reassemble', 'build', 'close',
  };

  static bool overridesFramework(InterfaceType type, String name, BindingScope scope) {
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
      i++;
      final String name = (p.name == null || p.name!.isEmpty || p.name == '_') ? 'arg$i' : p.name!;
      arguments.add(ActionArgument(name, p.type.getDisplayString()));
      parts.add(p.isNamed ? '$name: @arg{$name}' : '@arg{$name}');
    }
    return (parts.join(', '), arguments);
  }
}
