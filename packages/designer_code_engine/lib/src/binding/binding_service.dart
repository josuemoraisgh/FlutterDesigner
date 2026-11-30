import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';

import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import '../engine_exception.dart';
import '../model/argument_host.dart';
import '../model/widget_node.dart';
import '../project/project_info.dart';
import 'binding_model.dart';
import 'binding_scope.dart';
import 'context_accessors.dart';
import 'inference/inferred_state.dart';
import 'inference/package_graph.dart';
import 'inference/state_apis.dart';
import 'project_symbols.dart';
import 'provided_types.dart';
import 'recipes/recipe_adapter.dart';
import 'recipes/recipe_catalog.dart';
import 'recipes/state_recipe.dart';
import 'state_actions.dart';

/// Data binding (§20 literal / expression / binding) and state-management
/// actions (§31, §32) at a widget: what a property can be bound to, and
/// which state changes an event can trigger.
///
/// Nothing here knows a particular package. Everything is inferred from the
/// project's dependencies by the shape of their APIs ([InferredState]:
/// registrations, lookups, keys, tracking wrappers; `X.of(context)`,
/// `BuildContext` extensions, members of any type). Optional recipes in the
/// project's or a package's `flutter_designer.yaml` add or correct
/// behavior, interpreted by [RecipeAdapter].
class BindingService {
  BindingService({
    required this.project,
    required this.catalog,
    required List<BindingSourceProvider> sources,
    required List<EventActionProvider> actions,
  }) : _sources = List<BindingSourceProvider>.unmodifiable(sources),
       _actions = List<EventActionProvider>.unmodifiable(actions);

  factory BindingService.standard(ProjectInfo project) {
    final RecipeCatalog catalog = RecipeCatalog.load(project);
    final List<RecipeAdapter> recipes = <RecipeAdapter>[for (final StateRecipe r in catalog.recipes) RecipeAdapter(r)];
    // Values a recipe presents (with the wrapper that makes them rebuild) or
    // uses as a handle are not offered again as plain scope values.
    final List<ClassRef> handledByRecipes = <ClassRef>[
      for (final StateRecipe r in catalog.recipes) ...<ClassRef>[
        for (final SubjectSelector s in r.subjects)
          if (s is ScopeSubjects) s.type else if (s is VariableSubjects) s.type,
        ?r.requiresRef,
      ],
    ];
    bool handled(DartType type) => handledByRecipes.any((ClassRef ref) => FlutterTypes.isSubtypeOf(type, ref));
    return BindingService(
      project: project,
      catalog: catalog,
      sources: <BindingSourceProvider>[
        ScopeValueSources(handled: handled),
        ...recipes,
        const InferredState(),
        const ContextAccessorSources(),
        ScopeValueSources(handled: handled, origins: const <ValueOrigin>{ValueOrigin.library}),
      ],
      actions: <EventActionProvider>[
        const SetStateActions(),
        ...recipes,
        const InferredState(),
        const CallbackActions(),
        const MethodActions(),
        const ContextAccessorSources(),
      ],
    );
  }

  final ProjectInfo project;
  final RecipeCatalog catalog;
  final List<BindingSourceProvider> _sources;
  final List<EventActionProvider> _actions;

  late final PackageGraph graph = PackageGraph.load(project);

  // Per analysis session (element identity is per session): a session lives
  // until a file changes, so consecutive requests reuse all of this.
  AnalysisSession? _session;
  Map<String, List<InterfaceType>> _provided = const <String, List<InterfaceType>>{};
  StateApis _apis = StateApis.empty;
  ProjectSymbols? _symbols;
  final Map<LibraryElement, List<ContextAccessor>> _accessors = <LibraryElement, List<ContextAccessor>>{};

  Future<void> _prepare(AnalysisSession session) async {
    if (identical(_session, session)) return;
    _symbols = await ProjectSymbols.load(session, project);
    _provided = await ProvidedTypes.scan(session, project, graph);
    _apis = await StateApis.load(session, project, graph);
    _accessors.clear();
    _session = session;
  }

  Future<BindingEnvironment> environmentAt(WidgetNode node, ResolvedUnitResult unit, {bool targetIsText = false}) async {
    final AnalysisSession session = unit.session;
    await _prepare(session);
    final ProjectSymbols symbols = _symbols!;
    final List<ContextAccessor> accessors =
        _accessors[unit.libraryElement] ??= await ContextAccessorIndex.load(session, project, unit.libraryElement, symbols);
    return BindingEnvironment(
      BindingScope.at(node.expression, unit),
      symbols,
      provided: _provided,
      accessors: accessors,
      apis: _apis,
      graph: graph,
      reactivity: Reactivity(_apis, graph),
      targetIsText: targetIsText,
    );
  }

  /// What the designer inferred from each dependency (for the IDE and agents).
  Future<StateApis> stateApis(AnalysisSession session) async {
    await _prepare(session);
    return _apis;
  }

  /// Values the property `path.name` of [node] can be bound to.
  Future<({DartType type, List<BindingCandidate> candidates})> candidates(
    WidgetNode node,
    ResolvedUnitResult unit, {
    required String name,
    List<String> path = const <String>[],
  }) async {
    final DartType target = PropertyTypes.resolve(node, unit, name: name, path: path);
    final BindingEnvironment environment = await environmentAt(node, unit, targetIsText: unit.typeSystem.promoteToNonNull(target).isDartCoreString);
    final List<ValueSource> sources = <ValueSource>[
      for (final BindingSourceProvider provider in _sources) ...provider.sources(environment),
    ];
    final Reactivity? reactivity = environment.reactivity;
    return (
      type: target,
      candidates: BindingCandidateCollector(
        environment.scope,
        target,
        isContainer: reactivity == null ? null : reactivity.isStateObject,
      ).collect(sources),
    );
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

  /// Actions available to the events of [node] (one per generated code:
  /// the first provider offering it wins).
  Future<List<StateAction>> actions(WidgetNode node, ResolvedUnitResult unit) async {
    final BindingEnvironment environment = await environmentAt(node, unit);
    final Map<String, StateAction> byCode = <String, StateAction>{};
    for (final EventActionProvider provider in _actions) {
      for (final StateAction action in provider.actions(environment)) {
        byCode.putIfAbsent(action.template, () => action);
      }
    }
    return byCode.values.toList();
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
