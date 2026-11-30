import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/type.dart';

import '../binding/binding_model.dart';
import '../binding/binding_service.dart';
import '../binding/context_accessors.dart';
import '../binding/inference/package_graph.dart';
import '../binding/inference/state_apis.dart';
import '../binding/project_symbols.dart';
import '../binding/provided_types.dart';
import '../binding/recipes/state_recipe.dart';
import '../registry/template_builder.dart';
import '../registry/widget_definition.dart';
import '../registry/widget_registry.dart';
import 'project_info.dart';

/// What the designer learned, by itself, from each dependency in the
/// pubspec: widgets for the palette, how state is registered and read, what
/// makes it rebuild, what a `BuildContext` exposes, and which optional
/// recipes refine it. Shown to the user (transparency) and to agents.
abstract final class PackageProfiles {
  static Future<List<Map<String, Object?>>> build({
    required AnalysisSession session,
    required ProjectInfo project,
    required WidgetRegistry registry,
    required BindingService bindings,
  }) async {
    final PackageGraph graph = bindings.graph;
    final StateApis apis = await bindings.stateApis(session);
    final Map<String, List<InterfaceType>> provided = await ProvidedTypes.scan(session, project, graph);
    final ProjectSymbols symbols = await ProjectSymbols.load(session, project);
    final List<ContextAccessor> accessors = symbols.libraries.isEmpty
        ? const <ContextAccessor>[]
        : await ContextAccessorIndex.load(session, project, symbols.libraries.first, symbols);
    final List<WidgetDefinition> widgets = await registry.all();

    final Map<String, _Profile> profiles = <String, _Profile>{
      for (final String d in project.thirdPartyDependencies) d: _Profile(d, direct: true, version: project.lockedVersions[d]),
    };
    _Profile of(String package) =>
        profiles.putIfAbsent(package, () => _Profile(package, direct: false, version: project.lockedVersions[package]));

    for (final WidgetDefinition w in widgets) {
      if (w.package != null && profiles.containsKey(w.package)) of(w.package!).widgets.add(w.displayName);
    }
    for (final TypeLookup l in <TypeLookup>[...apis.contextLookups, ...apis.globalLookups]) {
      final String call = TemplateRenderer.display(l.template.replaceAll('{T}', 'T').replaceAll('{context}', 'context'));
      of(l.package).lookups.add('$call${l.reactive ? ' (reactive)' : ''}');
    }
    for (final KeyLookup k in apis.keyLookups) {
      of(k.package).keys.add('${k.handle.name}.${k.method}(${k.key.name})${k.reactive ? ' (reactive)' : ''}');
    }
    for (final TrackingWrapper w in apis.wrappers) {
      of(w.package).wrappers.add(w.widget);
    }
    for (final MapEntry<String, List<InterfaceType>> e in provided.entries) {
      if (e.key.contains('/')) continue;
      of(e.key).registered.addAll(<String>[for (final InterfaceType t in e.value) t.element.name!]);
    }
    for (final ContextAccessor a in accessors) {
      final String? package = RegExp(r'\|package:([^/]+)/').firstMatch(a.template)?.group(1);
      if (package != null && graph.isThirdParty(package)) {
        of(package).accessors.add(TemplateRenderer.display(a.template.replaceAll('{context}', 'context')));
      }
    }
    for (final StateRecipe r in bindings.catalog.recipes) {
      for (final String package in r.packages) {
        if (profiles.containsKey(package)) of(package).recipes.add('${r.id} (${r.origin})');
      }
    }
    final List<_Profile> ordered = profiles.values.where((_Profile p) => p.direct || !p.isEmpty).toList()
      ..sort((_Profile a, _Profile b) => a.direct == b.direct ? a.name.compareTo(b.name) : (a.direct ? -1 : 1));
    return <Map<String, Object?>>[for (final _Profile p in ordered) p.toJson()];
  }

  /// A one-line summary (`12 widgets · state: context.watch<T>() … · wraps: Observer`).
  static String summary(Map<String, Object?> profile) {
    final List<String> parts = <String>[];
    final List<Object?> widgets = profile['widgets']! as List<Object?>;
    if (widgets.isNotEmpty) parts.add('${profile['widgetCount']} widgets');
    final Map<String, Object?> state = profile['state']! as Map<String, Object?>;
    final List<Object?> lookups = <Object?>[...state['lookups']! as List<Object?>, ...state['keys']! as List<Object?>];
    if (lookups.isNotEmpty) parts.add('state: ${lookups.join(', ')}');
    final List<Object?> wrappers = state['wrappers']! as List<Object?>;
    if (wrappers.isNotEmpty) parts.add('rebuilds with ${wrappers.join(', ')}');
    final List<Object?> registered = state['registered']! as List<Object?>;
    if (registered.isNotEmpty) parts.add('app registers ${registered.join(', ')}');
    final List<Object?> accessors = profile['accessors']! as List<Object?>;
    if (accessors.isNotEmpty) parts.add('${accessors.length} context values');
    return parts.isEmpty ? 'nothing designer-relevant found' : parts.join(' · ');
  }
}

class _Profile {
  _Profile(this.name, {required this.direct, this.version});

  final String name;
  final bool direct;
  final String? version;
  final List<String> widgets = <String>[];
  final Set<String> lookups = <String>{};
  final Set<String> keys = <String>{};
  final Set<String> wrappers = <String>{};
  final Set<String> registered = <String>{};
  final Set<String> accessors = <String>{};
  final Set<String> recipes = <String>{};

  bool get isEmpty => widgets.isEmpty && lookups.isEmpty && keys.isEmpty && wrappers.isEmpty && registered.isEmpty && accessors.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'version': version,
    'direct': direct,
    'widgetCount': widgets.length,
    'widgets': (widgets..sort()).take(15).toList(),
    'state': <String, Object?>{
      'lookups': lookups.toList(),
      'keys': keys.toList(),
      'wrappers': wrappers.toList(),
      'registered': registered.toList()..sort(),
    },
    'accessors': accessors.take(20).toList(),
    'recipes': recipes.toList(),
  };
}
