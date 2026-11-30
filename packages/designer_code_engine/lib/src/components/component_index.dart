import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:path/path.dart' as p;

import '../binding/project_symbols.dart';
import '../project/project_info.dart';
import '../registry/analyzer_widget_discovery.dart';
import '../registry/widget_definition.dart';
import '../registry/widget_registry.dart';
import 'component_config.dart';
import 'preview_values.dart';

/// The project's component index (§8): every widget class declared by the
/// project or its local (path/workspace) packages, with where it lives, its
/// role, inheritance, required inputs and whether it can be run in
/// isolation as-is (every required parameter has a design-time value).
/// Searchable by name, package, file, category and kind (§9).
class ComponentIndex {
  ComponentIndex({required this.project, required this.registry});

  final ProjectInfo project;
  final WidgetRegistry registry;

  /// [file]: only the components declared in that file (CodeLens).
  Future<List<Map<String, Object?>>> list(AnalysisSession session, {String? query, String? file}) async {
    final String? only = file == null ? null : p.normalize(p.absolute(file)).toLowerCase();
    final List<WidgetDefinition> local = <WidgetDefinition>[
      for (final WidgetDefinition d in await registry.all())
        if (d.location != null && !d.id.startsWith('preview:') && (only == null || p.normalize(d.location!.path).toLowerCase() == only)) d,
    ]..sort((WidgetDefinition a, WidgetDefinition b) => a.className.compareTo(b.className));
    final List<WidgetDefinition> matching = query == null || query.trim().isEmpty ? local : local.where((WidgetDefinition d) => _matches(d, query)).toList();
    final ComponentConfig config = ComponentConfig.load(project.root);
    final ProjectSymbols symbols = await ProjectSymbols.load(session, project);
    final PreviewValues values = PreviewValues.standard(factories: config.factories, project: ProjectFactories.index(symbols.libraries));
    final List<Map<String, Object?>> result = <Map<String, Object?>>[];
    for (final WidgetDefinition d in matching) {
      final ({List<String> missing, List<Map<String, Object?>> parameters})? shape = await _shape(session, d, values, config);
      final List<String>? missing = shape?.missing;
      result.add(<String, Object?>{
        'id': d.id,
        'name': d.className,
        'kind': d.kind.name,
        'package': d.package ?? project.name,
        'category': d.category,
        'file': d.location!.path,
        'line': d.location!.line,
        'supertypes': d.supertypes,
        'parameters': shape?.parameters ?? const <Object?>[],
        'required': <Object?>[
          for (final Map<String, Object?> p in shape?.parameters ?? const <Map<String, Object?>>[])
            if (p['required'] == true) <String, Object?>{'name': p['name'], 'type': p['type']},
        ],
        'previewable': missing != null && missing.isEmpty,
        if (missing != null && missing.isNotEmpty) 'missing': missing,
        'scenarios': <String>['Default', for (final ComponentScenario s in config.scenarios[d.className] ?? const <ComponentScenario>[]) s.name],
      });
    }
    return result;
  }

  static bool _matches(WidgetDefinition d, String query) {
    final String q = query.toLowerCase();
    return <String?>[d.className, d.displayName, d.package, d.category, d.location?.path, d.kind.name]
        .any((String? s) => s != null && s.toLowerCase().contains(q));
  }

  /// The constructor's parameters (`key` aside), and the required ones no design-time value
  /// could be produced for; null when the class cannot be read.
  static Future<({List<String> missing, List<Map<String, Object?>> parameters})?> _shape(
    AnalysisSession session,
    WidgetDefinition d,
    PreviewValues values,
    ComponentConfig config,
  ) async {
    final SomeUnitElementResult unit = await session.getUnitElement(d.location!.path);
    if (unit is! UnitElementResult) return null;
    final ClassElement? element = unit.fragment.element.getClass(d.className);
    final ConstructorElement? constructor = element == null ? null : AnalyzerWidgetDiscovery.preferredConstructor(element);
    if (element == null || constructor == null) return null;
    final List<String> missing = values
        .instantiate(element, constructor, importId: element.library.uri.toString(), overrides: config.defaults[d.className] ?? const <String, String>{})
        .missing;
    return (
      missing: missing,
      parameters: <Map<String, Object?>>[
        for (final FormalParameterElement p in constructor.formalParameters)
          if (p.name != 'key')
            <String, Object?>{
              'name': p.name,
              'type': p.type.getDisplayString(),
              'required': p.isRequired,
              'named': p.isNamed,
              'default': ?p.defaultValueCode,
            },
      ],
    );
  }
}
