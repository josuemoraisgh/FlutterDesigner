import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'analysis/analysis_workspace.dart';
import 'analysis/flutter_types.dart';
import 'binding/binding_model.dart';
import 'binding/binding_service.dart';
import 'components/component_host_generator.dart';
import 'components/component_index.dart';
import 'edits/edit_operation.dart';
import 'edits/edit_transaction.dart';
import 'edits/formatting.dart';
import 'edits/name_qualifier.dart';
import 'edits/operations/binding_operations.dart';
import 'edits/operations/event_operations.dart';
import 'edits/operations/convert_operation.dart';
import 'edits/operations/phase3_operations.dart';
import 'edits/operations/preview_operations.dart';
import 'edits/operations/property_operations.dart';
import 'edits/operations/structure_operations.dart';
import 'edits/operations/wrap_operations.dart';
import 'edits/text_edit.dart';
import 'engine_exception.dart';
import 'model/source_outline.dart';
import 'model/widget_clipboard.dart';
import 'model/widget_describer.dart';
import 'model/widget_node.dart';
import 'project/entrypoint_generator.dart';
import 'project/package_profiles.dart';
import 'project/preview_generator.dart';
import 'project/route_discovery.dart';
import 'project/project_info.dart';
import 'registry/providers.dart';
import 'registry/widget_definition.dart';
import 'registry/widget_registry.dart';
import 'values/codecs.dart';
import 'values/value_codec.dart';

/// Engine version reported in the handshake.
const String engineVersion = '0.3.0';

/// Version of the IDE <-> engine JSON-RPC API.
const String engineProtocolVersion = '1.0.0';

/// Facade and composition root of the code engine. Wires concrete
/// implementations together; every collaborator depends on abstractions.
class DesignerCodeEngine {
  DesignerCodeEngine._({
    required this.workspace,
    required ProjectInfo project,
    required this.codecs,
    required this.entrypoints,
    required List<EditOperation> operations,
  }) : _project = project,
       _operations = operations {
    _rebuildProjectServices();
  }

  /// Opens [projectRoot] (the folder containing pubspec.yaml).
  factory DesignerCodeEngine.open({required String projectRoot, String? sdkPath, AnalysisWorkspace? workspace}) {
    final ProjectInfo project = ProjectInfo.load(projectRoot);
    return DesignerCodeEngine._(
      workspace: workspace ?? AnalyzerWorkspace(projectRoot: project.root, sdkPath: sdkPath),
      project: project,
      codecs: defaultCodecs(),
      entrypoints: const EntrypointGenerator(),
      operations: defaultOperations,
    );
  }

  static const List<EditOperation> defaultOperations = <EditOperation>[
    SetPropertyOperation(),
    SetPropertiesOperation(),
    RemovePropertyOperation(),
    CreateEventHandlerOperation(),
    SetPropertyManyOperation(),
    SetEventActionOperation(),
    BindPropertyOperation(),
    ConvertWidgetOperation(),
    InsertWidgetOperation(),
    DeleteWidgetOperation(),
    MoveWidgetOperation(),
    MoveSiblingOperation(),
    DuplicateWidgetOperation(),
    WrapWidgetOperation(),
    UnwrapWidgetOperation(),
    AddPreviewOperation(),
  ];

  final AnalysisWorkspace workspace;
  final ValueCodecRegistry codecs;
  final EntrypointGenerator entrypoints;
  final List<EditOperation> _operations;
  ProjectInfo _project;
  late WidgetRegistry registry;
  late EditTransactionRunner _edits;
  late WidgetDescriber _describer;
  late BindingService _bindings;

  ProjectInfo get project => _project;

  void _rebuildProjectServices() {
    registry = WidgetRegistry.standard(
      project: _project,
      projectWidgets: ProjectWidgetProvider(workspace: workspace, project: _project),
      packages: PackageWidgetProvider(workspace: workspace, project: _project),
    );
    _describer = WidgetDescriber(codecs);
    _bindings = BindingService.standard(_project);
    _edits = EditTransactionRunner(
      workspace: workspace,
      operations: _operations,
      codecs: codecs,
      registry: registry,
      families: LibraryFamilyResolver(_project),
      formatting: FormattingPolicy(FormatterOptions.load(_project.root)),
      bindings: _bindings,
    );
  }

  Map<String, Object?> info() => <String, Object?>{
    'engineVersion': engineVersion,
    'protocolVersion': engineProtocolVersion,
    'projectRoot': _project.root,
    'operations': _edits.operationNames.toList(),
  };

  String _path(String file) => p.isAbsolute(file) ? p.normalize(file) : p.normalize(p.join(_project.root, file));

  Future<T> _withOptionalContent<T>(String path, String? content, Future<T> Function() action) =>
      content == null ? action() : workspace.withContent(path, content, action);

  /// The widget at a creation location (`{line, column}`) or `{offset}`.
  static WidgetNode _nodeAt(ResolvedUnitResult unit, Map<String, Object?> target) {
    final NodeLocator locator = NodeLocator(unit.unit);
    WidgetNode? node;
    final Object? offset = target['offset'];
    if (offset is int) {
      node = locator.atCreationOffset(offset) ?? locator.enclosing(offset);
    } else {
      final Object? line = target['line'];
      final Object? column = target['column'];
      if (line is! int || column is! int) throw EngineException('invalidParams', 'target needs line/column or offset');
      try {
        node = locator.atCreationOffset(LineColumn.offsetOf(unit.lineInfo, line, column));
      } on RangeError {
        node = null;
      }
    }
    if (node == null) throw EngineException('nodeNotFound', 'No widget constructor call at $target in ${unit.path}');
    return node;
  }

  /// Describes the widget at a creation location / offset.
  Future<Map<String, Object?>> describeWidget(String file, {String? content, required Map<String, Object?> target}) {
    final String path = _path(file);
    return _withOptionalContent(path, content, () async {
      final ResolvedUnitResult unit = await workspace.resolve(path);
      return <String, Object?>{'path': path, ..._describer.describe(_nodeAt(unit, target), unit)};
    });
  }

  /// Values the property `path.name` of a widget can be bound to (§20).
  Future<Map<String, Object?>> bindings(
    String file, {
    String? content,
    required Map<String, Object?> target,
    required String name,
    List<String> path = const <String>[],
  }) {
    final String filePath = _path(file);
    return _withOptionalContent(filePath, content, () async {
      final ResolvedUnitResult unit = await workspace.resolve(filePath);
      final (:type, :candidates) = await _bindings.candidates(_nodeAt(unit, target), unit, name: name, path: path);
      return <String, Object?>{
        'type': type.getDisplayString(),
        'candidates': <Map<String, Object?>>[for (final BindingCandidate c in candidates) c.toJson()],
      };
    });
  }

  /// State-management actions available to a widget's events (§31/§32).
  Future<Map<String, Object?>> eventActions(String file, {String? content, required Map<String, Object?> target}) {
    final String path = _path(file);
    return _withOptionalContent(path, content, () async {
      final ResolvedUnitResult unit = await workspace.resolve(path);
      final List<StateAction> actions = await _bindings.actions(_nodeAt(unit, target), unit);
      return <String, Object?>{
        'adapters': <String>{for (final StateAction a in actions) a.group}.toList(),
        'actions': <Map<String, Object?>>[for (final StateAction a in actions) a.toJson()],
      };
    });
  }

  /// Source + required imports of a widget, for copy/paste across files.
  Future<Map<String, Object?>> copyWidget(String file, {String? content, required Map<String, Object?> target}) {
    final String path = _path(file);
    return _withOptionalContent(path, content, () async {
      final ResolvedUnitResult unit = await workspace.resolve(path);
      final NodeLocator locator = NodeLocator(unit.unit);
      final Object? line = target['line'];
      final Object? column = target['column'];
      final WidgetNode? node = line is int && column is int
          ? locator.atCreationOffset(LineColumn.offsetOf(unit.lineInfo, line, column))
          : null;
      if (node == null) throw EngineException('nodeNotFound', 'No widget constructor call at $target in $path');
      return WidgetClipboard.copy(unit, node).toJson();
    });
  }

  Future<Map<String, Object?>> outline(String file, {String? content}) {
    final String path = _path(file);
    return _withOptionalContent(path, content, () async => SourceOutline.build(await workspace.resolve(path)));
  }

  /// Runs an edit transaction; returns the new content (not written).
  Future<Map<String, Object?>> edit(
    String file, {
    String? content,
    required String operation,
    required Map<String, Object?> params,
  }) async {
    final String path = _path(file);
    final Map<String, Object?> result = await _edits.run(path: path, content: content, operation: operation, params: params);
    return <String, Object?>{'path': path, ...result};
  }

  Future<Map<String, Object?>> palette() => registry.toJson();

  Future<List<Map<String, Object?>>> discoverPackage(String package) async => <Map<String, Object?>>[
    for (final WidgetDefinition d in await registry.discoverPackage(package)) d.toJson(),
  ];

  Future<List<Map<String, Object?>>> wrappers() async => <Map<String, Object?>>[
    for (final WidgetDefinition d in await registry.wrappers()) d.toJson(),
  ];

  Map<String, Object?> projectInfo() {
    final PackageLocation? cupertino = _project.packages['cupertino_icons'];
    final String? cupertinoFont = cupertino == null ? null : p.join(cupertino.root, 'assets', 'CupertinoIcons.ttf');
    return <String, Object?>{
      ..._project.toJson(),
      'iconFonts': <String, Object?>{
        if (cupertinoFont != null && File(cupertinoFont).existsSync()) 'CupertinoIcons': cupertinoFont,
      },
    };
  }

  final Map<String, List<Map<String, Object?>>> _iconCache = <String, List<Map<String, Object?>>>{};

  /// Icon constants (`Icons`, `CupertinoIcons`) with code points, read from
  /// the constant values by the analyzer, for the icon browser.
  Future<List<Map<String, Object?>>> icons(String className) async {
    final List<Map<String, Object?>>? cached = _iconCache[className];
    if (cached != null) return cached;
    final String uri = LibraryFamilyResolver(_project).resolve(
      className == 'CupertinoIcons' ? LibraryFamilyResolver.cupertino : LibraryFamilyResolver.material,
      const <String>[],
    );
    final SomeLibraryElementResult result = await workspace.query(
      p.join(_project.root, 'lib'),
      (AnalysisSession session) => session.getLibraryByUri(uri),
    );
    if (result is! LibraryElementResult) throw EngineException('libraryNotFound', 'Cannot load $uri');
    final Element? host = result.element.exportNamespace.get2(className);
    if (host is! InterfaceElement) throw EngineException('unknownIcons', '$className is not available in $uri');
    final List<Map<String, Object?>> icons = <Map<String, Object?>>[];
    for (final FieldElement field in host.fields) {
      if (!field.isStatic || !field.isConst || !FlutterTypes.isExactly(field.type, FlutterTypes.iconData)) continue;
      final DartObject? value = field.computeConstantValue();
      final int? codePoint = value?.getField('codePoint')?.toIntValue();
      if (codePoint == null) continue;
      icons.add(<String, Object?>{
        'name': field.name,
        'codePoint': codePoint,
        'fontFamily': value?.getField('fontFamily')?.toStringValue(),
        'fontPackage': value?.getField('fontPackage')?.toStringValue(),
      });
    }
    return _iconCache[className] = icons;
  }

  /// What the designer learned from each dependency (widgets, state APIs,
  /// reactivity, context values, recipes) — inferred, no configuration.
  Future<List<Map<String, Object?>>> packageProfiles() => workspace.query(
    p.join(_project.root, 'lib'),
    (AnalysisSession session) => PackageProfiles.build(session: session, project: _project, registry: registry, bindings: _bindings),
  );

  /// Navigation targets declared by the app (named routes, go_router paths).
  Map<String, Object?> routes() => <String, Object?>{
    'routes': RouteDiscovery.discover(_project.root),
    'usesGoRouter': _project.dependsOn('go_router'),
  };

  /// Generates the palette previews (validated) and the designer entrypoint.
  Future<Map<String, Object?>> generateEntrypoint({String target = 'lib/main.dart'}) async {
    final Map<String, Object?> previews = await generatePreviews();
    return <String, Object?>{...entrypoints.generate(_project, target: target), 'previews': previews};
  }

  /// Component Session (§10–§15): generates the host that runs one widget
  /// class (or `@Preview` function) in isolation, then the palette previews
  /// it imports. Nothing is written when the component cannot be built
  /// (`ok: false` with `missing` / `problems`).
  Future<Map<String, Object?>> generateComponentHost(ComponentHostRequest request) async {
    final Map<String, Object?> host = await ComponentHostGenerator(
      workspace: workspace,
      project: _project,
      stateApis: _bindings.stateApis,
    ).generate(ComponentHostRequest(
      file: _path(request.file),
      name: request.name,
      environment: request.environment,
      scenario: request.scenario,
      arguments: request.arguments,
      constructor: request.constructor,
      target: request.target,
    ));
    if (host['ok'] != true) return host;
    final Map<String, Object?> previews = await generatePreviews();
    return <String, Object?>{...host, 'previews': <String, Object?>{'count': previews['count'], 'dropped': previews['dropped']}};
  }

  /// The project's component index (§8/§9), optionally filtered.
  Future<List<Map<String, Object?>>> components({String? query, String? file}) => workspace.query(
    p.join(_project.root, 'lib'),
    (AnalysisSession session) => ComponentIndex(project: _project, registry: registry).list(session, query: query, file: file == null ? null : _path(file)),
  );

  Future<Map<String, Object?>> generatePreviews() =>
      PreviewGenerator(workspace: workspace, project: _project, registry: registry).generate();

  /// Files changed on disk. Reloads project metadata when pubspec /
  /// package config / designer metadata changed; refreshes the registry
  /// lazily when library files changed.
  Future<void> filesChanged(List<String> files) async {
    final List<String> paths = files.map(_path).toList();
    workspace.filesChanged(paths);
    final bool projectChanged = paths.any((String f) {
      final String name = p.basename(f);
      return name == 'pubspec.yaml' || name == 'package_config.json' || name == 'flutter_designer.yaml' || name == 'analysis_options.yaml';
    });
    if (projectChanged) {
      if (paths.any((String f) => p.basename(f) == 'package_config.json' || p.basename(f) == 'pubspec.yaml')) {
        await workspace.packagesChanged();
      }
      _project = ProjectInfo.load(_project.root);
      _rebuildProjectServices();
    } else if (paths.any((String f) => f.endsWith('.dart'))) {
      await registry.refresh();
    }
  }

  Future<void> dispose() => workspace.dispose();
}
