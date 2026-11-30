import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../engine_exception.dart';
import '../model/argument_host.dart';
import '../model/widget_node.dart';
import '../project/project_info.dart';
import 'binding_model.dart';
import 'binding_scope.dart';
import 'project_symbols.dart';
import 'state_adapters.dart';

/// Data binding (§20 literal / expression / binding) and state-management
/// actions (§31, §32) at a widget: what a property can be bound to, and
/// which state changes an event can trigger.
///
/// Depends only on the provider abstractions; the concrete adapters are
/// chosen by the composition root from the project's dependencies.
class BindingService {
  BindingService({
    required this.project,
    required List<BindingSourceProvider> sources,
    required List<EventActionProvider> actions,
  }) : _sources = List<BindingSourceProvider>.unmodifiable(sources),
       _actions = List<EventActionProvider>.unmodifiable(actions);

  factory BindingService.standard(ProjectInfo project) {
    final List<StateManagementAdapter> adapters = StateManagementAdapters.standard(project);
    return BindingService(
      project: project,
      sources: <BindingSourceProvider>[const ScopeValueSources(), ...adapters],
      actions: adapters,
    );
  }

  final ProjectInfo project;
  final List<BindingSourceProvider> _sources;
  final List<EventActionProvider> _actions;

  Future<BindingEnvironment> environmentAt(WidgetNode node, ResolvedUnitResult unit) async => BindingEnvironment(
    BindingScope.at(node.expression, unit),
    await ProjectSymbols.load(unit.session, project),
  );

  /// Values the property `path.name` of [node] can be bound to.
  Future<({DartType type, List<BindingCandidate> candidates})> candidates(
    WidgetNode node,
    ResolvedUnitResult unit, {
    required String name,
    List<String> path = const <String>[],
  }) async {
    final DartType target = PropertyTypes.resolve(node, unit, name: name, path: path);
    final BindingEnvironment environment = await environmentAt(node, unit);
    final List<ValueSource> sources = <ValueSource>[
      for (final BindingSourceProvider provider in _sources) ...provider.sources(environment),
    ];
    return (type: target, candidates: BindingCandidateCollector(environment.scope, target).collect(sources));
  }

  /// The candidate [id] (as listed by [candidates]); refuses ids that are not
  /// valid at this position any more.
  Future<BindingCandidate> candidate(
    WidgetNode node,
    ResolvedUnitResult unit, {
    required String name,
    List<String> path = const <String>[],
    required String id,
  }) async {
    final (type: _, :List<BindingCandidate> candidates) = await this.candidates(node, unit, name: name, path: path);
    for (final BindingCandidate c in candidates) {
      if (c.id == id) return c;
    }
    throw EngineException('unknownBinding', '"$id" is not a value ${<String>[...path, name].join('.')} can be bound to here.');
  }

  /// State-management actions available to the events of [node].
  Future<List<StateAction>> actions(WidgetNode node, ResolvedUnitResult unit) async {
    final BindingEnvironment environment = await environmentAt(node, unit);
    return <StateAction>[for (final EventActionProvider provider in _actions) ...provider.actions(environment)];
  }

  Future<StateAction> action(WidgetNode node, ResolvedUnitResult unit, String id) async {
    for (final StateAction a in await actions(node, unit)) {
      if (a.id == id) return a;
    }
    throw EngineException('unknownAction', '"$id" is not an action available at ${node.displayName}.');
  }
}

/// Static type of a (possibly nested) property: `style.color` of a `Text`
/// is `Color?`, whether `style:` is written, missing, or an expression
/// edited through `copyWith`.
abstract final class PropertyTypes {
  static DartType resolve(WidgetNode node, ResolvedUnitResult unit, {required String name, List<String> path = const <String>[]}) {
    List<FormalParameterElement> parameters = node.parameters;
    ArgumentHost? host = ArgumentHost.creation(node.expression);
    for (final String segment in path) {
      final FormalParameterElement parameter = _find(parameters, segment);
      final Expression? argument = host?.argumentFor(parameter);
      final ArgumentHost? nested = argument == null ? null : ArgumentHost.of(argument);
      if (nested != null) {
        host = nested;
        parameters = nested.parameters;
        continue;
      }
      host = null;
      final MethodElement? copyWith = argument == null ? null : CompositeTypes.copyWithOf(argument.staticType);
      if (copyWith != null) {
        parameters = copyWith.formalParameters;
        continue;
      }
      final ConstructorElement? constructor = CompositeTypes.concreteClass(parameter.type, unit)?.unnamedConstructor;
      if (constructor == null) {
        throw EngineException('notComposite', '"$segment" (${parameter.type.getDisplayString()}) has no editable properties.');
      }
      parameters = constructor.formalParameters;
    }
    return _find(parameters, name).type;
  }

  static FormalParameterElement _find(List<FormalParameterElement> parameters, String name) {
    for (final FormalParameterElement p in parameters) {
      if (p.name == name) return p;
    }
    throw EngineException('unknownProperty', 'No parameter "$name".');
  }
}
