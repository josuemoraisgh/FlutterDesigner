import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../analysis/analysis_workspace.dart';
import '../project/project_info.dart';
import 'package:analyzer/source/line_info.dart';

import 'analyzer_widget_discovery.dart';
import 'widget_classifier.dart';
import 'widget_definition.dart';

/// Widgets declared in the user's project (`lib/**.dart`), discovered with the
/// analyzer element model (no body resolution: fast).
class ProjectWidgetProvider implements WidgetProvider {
  ProjectWidgetProvider({required this.workspace, required this.project});

  final AnalysisWorkspace workspace;
  final ProjectInfo project;

  static const String group = 'Project';

  @override
  String get name => 'project';

  /// Per file: a signature of what discovery depends on, and the result.
  final Map<String, (String, List<WidgetDefinition>)> _cache = <String, (String, List<WidgetDefinition>)>{};

  /// Files seen and files (re)analyzed by the last [definitions] call (§6).
  ({int files, int analyzed}) lastScan = (files: 0, analyzed: 0);

  /// Incremental: a file is re-analyzed only when its signature changed —
  /// its modification stamp, or the inheritance/constructor shape of its
  /// classes (a base class edited elsewhere changes the derived ones).
  /// Deleted files drop out.
  @override
  Future<List<WidgetDefinition>> definitions() async {
    final Directory lib = Directory(p.join(project.root, 'lib'));
    if (!lib.existsSync()) return const <WidgetDefinition>[];
    final List<File> files = lib
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart') && !f.path.endsWith('.freezed.dart'))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));
    _cache.removeWhere((String path, _) => !files.any((File f) => f.path == path));
    final List<WidgetDefinition> result = <WidgetDefinition>[];
    int analyzed = 0;
    for (final File file in files) {
      final SomeUnitElementResult unitResult = await workspace.query(
        file.path,
        (AnalysisSession session) => session.getUnitElement(file.path),
      );
      if (unitResult is! UnitElementResult) continue;
      final List<ClassElement> classes = <ClassElement>[
        for (final ClassFragment fragment in unitResult.fragment.classes)
          if (AnalyzerWidgetDiscovery.isDesignable(fragment.element)) fragment.element,
      ];
      final String signature = '${file.lastModifiedSync().microsecondsSinceEpoch}|${classes.map(_signature).join(';')}';
      final (String, List<WidgetDefinition>)? cached = _cache[file.path];
      if (cached != null && cached.$1 == signature) {
        result.addAll(cached.$2);
        continue;
      }
      analyzed++;
      final List<WidgetDefinition> definitions = await _analyze(file, unitResult, classes);
      _cache[file.path] = (signature, definitions);
      result.addAll(definitions);
    }
    lastScan = (files: files.length, analyzed: analyzed);
    return result;
  }

  Future<List<WidgetDefinition>> _analyze(File file, UnitElementResult unitResult, List<ClassElement> classes) async {
    if (classes.isEmpty) return const <WidgetDefinition>[];
    final String relative = p.relative(file.path, from: p.join(project.root, 'lib')).replaceAll(r'\', '/');
    final String importUri = 'package:${project.name}/$relative';
    final String category = p.dirname(relative) == '.' ? 'lib' : p.dirname(relative);
    final SomeParsedUnitResult parsed = await workspace.query(file.path, (AnalysisSession s) async => s.getParsedUnit(file.path));
    final LineInfo lines = unitResult.fragment.lineInfo;
    return <WidgetDefinition>[
      for (final ClassElement element in classes)
        AnalyzerWidgetDiscovery.toDefinition(
          element,
          id: 'project:${element.name}',
          category: category,
          group: group,
          source: WidgetSource.project,
          importId: importUri,
          returnsScaffold: parsed is ParsedUnitResult && WidgetClassifier.returnsScaffold(element.name!, parsed.unit),
          location: _position(file.path, element, lines),
        ),
    ];
  }

  static SourcePosition? _position(String path, ClassElement element, LineInfo lines) {
    final int? offset = element.firstFragment.nameOffset;
    if (offset == null) return null;
    final CharacterLocation at = lines.getLocation(offset);
    return SourcePosition(path: path, line: at.lineNumber, column: at.columnNumber);
  }

  static String _signature(ClassElement element) {
    final ConstructorElement? ctor = AnalyzerWidgetDiscovery.preferredConstructor(element);
    final String parameters = <String>[
      for (final FormalParameterElement p in ctor?.formalParameters ?? const <FormalParameterElement>[])
        '${p.name}:${p.type.getDisplayString()}:${p.isRequired}',
    ].join(',');
    return '${element.name}<${WidgetClassifier.inheritance(element).join('<')}>($parameters)';
  }
}

/// Widgets of third-party packages.
///
/// Two complementary mechanisms:
///  1. **Declarative metadata**: a package (or the project, on its behalf)
///     ships `flutter_designer.yaml` describing its designer-ready widgets,
///     categories, templates and property hints ("Designer Aware" packages).
///  2. **Autodiscovery** (on demand, per package): public widget classes
///     exported by `package:<name>/<name>.dart`, analyzed for constructors and
///     required parameters.
class PackageWidgetProvider implements WidgetProvider {
  PackageWidgetProvider({required this.workspace, required this.project});

  final AnalysisWorkspace workspace;
  final ProjectInfo project;

  static const String group = 'Packages';

  @override
  String get name => 'packages';

  /// Metadata-declared widgets of every dependency (cheap: reads YAML only).
  @override
  Future<List<WidgetDefinition>> definitions() async {
    final List<WidgetDefinition> result = <WidgetDefinition>[];
    for (final String package in project.thirdPartyDependencies) {
      final PackageLocation? location = project.packages[package];
      if (location == null) continue;
      result.addAll(DesignerMetadataFile.load(p.join(location.root, DesignerMetadataFile.fileName), package: package));
    }
    return result;
  }

  /// Path dependencies (monorepo packages, a local design system) are
  /// "Workspace Packages": edited alongside the app, shown apart (§56–§58).
  static const String workspaceGroup = 'Workspace Packages';

  /// A package resolved from a path, not from the pub cache.
  static bool isLocal(PackageLocation location) {
    final String root = p.normalize(location.root).replaceAll(r'', '/');
    return !root.contains('/Pub/Cache/') && !root.contains('/.pub-cache/') && !root.contains('/pub-cache/');
  }

  static SourcePosition? _position(InterfaceElement element) {
    final int? offset = element.firstFragment.nameOffset;
    final LibraryFragment fragment = element.firstFragment.libraryFragment;
    if (offset == null) return null;
    final CharacterLocation at = fragment.lineInfo.getLocation(offset);
    return SourcePosition(path: fragment.source.fullName, line: at.lineNumber, column: at.columnNumber);
  }

  /// Autodiscovers the designable widgets of [package]: every public
  /// library at the root of its `lib/` (`package:x/x.dart`, and siblings such
  /// as `signals_flutter.dart`), imported through the main one when possible.
  Future<List<WidgetDefinition>> discover(String package, {int limit = 400}) async {
    final PackageLocation? location = project.packages[package];
    if (location == null) return const <WidgetDefinition>[];
    final Directory lib = Directory(location.libRoot);
    if (!lib.existsSync()) return const <WidgetDefinition>[];
    final String main = 'package:$package/$package.dart';
    final List<String> uris = <String>[
      for (final FileSystemEntity f in lib.listSync())
        if (f is File && f.path.endsWith('.dart')) 'package:$package/${p.basename(f.path)}',
    ]..sort((String a, String b) => a == main ? -1 : (b == main ? 1 : a.compareTo(b)));
    final Map<String, WidgetDefinition> definitions = <String, WidgetDefinition>{};
    for (final String uri in uris) {
      final SomeLibraryElementResult result = await workspace.query(
        p.join(project.root, 'lib'),
        (AnalysisSession session) => session.getLibraryByUri(uri),
      );
      if (result is! LibraryElementResult) continue;
      final Map<String, Element> exported = result.element.exportNamespace.definedNames2;
      final List<String> names = exported.keys.toList()..sort();
      for (final String name in names) {
        final Element element = exported[name]!;
        if (definitions.containsKey(name) || element is! InterfaceElement || !AnalyzerWidgetDiscovery.isDesignable(element)) continue;
        final bool local = isLocal(location);
        definitions[name] = AnalyzerWidgetDiscovery.toDefinition(
          element,
          id: 'package:$package:$name',
          category: package,
          group: local ? workspaceGroup : group,
          source: WidgetSource.package,
          importId: uri,
          package: package,
          location: local ? _position(element) : null,
        );
        if (definitions.length >= limit) return definitions.values.toList();
      }
    }
    return definitions.values.toList();
  }
}

/// `flutter_designer.yaml`: declarative designer metadata.
///
/// ```yaml
/// widgets:
///   - class: SfCartesianChart
///     import: package:syncfusion_flutter_charts/charts.dart
///     category: Charts
///     displayName: Cartesian Chart
///     template: "@{SfCartesianChart}()"
///     const: false
///     wrap: "@{Card}(child: $child)"   # optional wrapper template
///     defaultSlot: child
///     icon: graph
///     description: Cartesian chart
///     important: [series, primaryXAxis]
///     hidden: [key]
///     designTimeData:            # previews + suggestions for required inputs
///       series: "const <CartesianSeries>[]"
/// ```
abstract final class DesignerMetadataFile {
  static const String fileName = 'flutter_designer.yaml';

  static List<WidgetDefinition> load(String path, {String? package}) {
    final File file = File(path);
    if (!file.existsSync()) return const <WidgetDefinition>[];
    final Object? yaml = loadYaml(file.readAsStringSync());
    if (yaml is! YamlMap || yaml['widgets'] is! YamlList) return const <WidgetDefinition>[];
    final List<WidgetDefinition> result = <WidgetDefinition>[];
    for (final Object? entry in yaml['widgets'] as YamlList) {
      if (entry is! YamlMap || entry['class'] is! String) continue;
      final String className = entry['class'] as String;
      final String importId = (entry['import'] as String?) ?? 'package:$package/$package.dart';
      List<String> list(String key) => <String>[
        if (entry[key] is YamlList)
          for (final Object? v in entry[key] as YamlList) '$v',
      ];
      result.add(
        WidgetDefinition(
          id: '${package == null ? 'project' : 'package:$package'}:$className',
          className: className,
          constructor: entry['constructor'] as String?,
          displayName: (entry['displayName'] as String?) ?? className,
          category: (entry['category'] as String?) ?? package ?? 'Project',
          group: package == null ? ProjectWidgetProvider.group : PackageWidgetProvider.group,
          source: package == null ? WidgetSource.project : WidgetSource.package,
          importId: importId,
          package: package,
          // Packages: default to a no-argument call; project overrides keep
          // the analyzer-generated template unless one is declared.
          template: (entry['template'] as String?) ?? (package == null ? null : '@{$className}()'),
          constCapable: entry['const'] == true,
          wrapTemplate: entry['wrap'] as String?,
          defaultSlot: entry['defaultSlot'] as String?,
          icon: entry['icon'] as String?,
          description: entry['description'] as String?,
          importantProperties: list('important'),
          hiddenProperties: list('hidden'),
          designTimeArguments: <String, String>{
            if (entry['designTimeData'] is YamlMap)
              for (final MapEntry<dynamic, dynamic> e in (entry['designTimeData'] as YamlMap).entries) '${e.key}': '${e.value}',
          },
        ),
      );
    }
    return result;
  }
}
