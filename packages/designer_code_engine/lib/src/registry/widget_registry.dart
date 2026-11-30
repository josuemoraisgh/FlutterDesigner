import 'package:path/path.dart' as p;

import '../engine_exception.dart';
import '../project/project_info.dart';
import 'preview_annotation_provider.dart';
import 'providers.dart';
import 'sdk_catalog.dart';
import 'widget_definition.dart';

/// Single entry point for widget metadata: composes providers (SDK catalog,
/// project autodiscovery, package metadata/autodiscovery) and applies the
/// project's own `flutter_designer.yaml` overrides.
class WidgetRegistry {
  WidgetRegistry({required List<WidgetProvider> providers, this.packages, this.project})
    : _providers = providers;

  final List<WidgetProvider> _providers;
  final PackageWidgetProvider? packages;
  final ProjectInfo? project;

  final Map<String, WidgetDefinition> _byId = <String, WidgetDefinition>{};
  final Map<String, List<WidgetDefinition>> _discoveredPackages = <String, List<WidgetDefinition>>{};
  bool _loaded = false;

  /// Reloads every provider (call after files or pubspec change). Widgets
  /// of every resolved dependency are discovered automatically (once per
  /// registry, i.e. per pubspec/package_config state).
  Future<void> refresh() async {
    _byId.clear();
    for (final WidgetProvider provider in _providers) {
      for (final WidgetDefinition d in await provider.definitions()) {
        _byId[d.id] = d;
      }
    }
    final PackageWidgetProvider? provider = packages;
    final ProjectInfo? info = project;
    if (provider != null && info != null) {
      for (final String package in info.thirdPartyDependencies) {
        if (!info.packages.containsKey(package)) continue;
        _discoveredPackages[package] ??= await provider.discover(package);
      }
    }
    for (final List<WidgetDefinition> list in _discoveredPackages.values) {
      for (final WidgetDefinition d in list) {
        _byId.putIfAbsent(d.id, () => d);
      }
    }
    _applyProjectOverrides();
    _loaded = true;
  }

  void _applyProjectOverrides() {
    final ProjectInfo? info = project;
    if (info == null) return;
    for (final WidgetDefinition override in DesignerMetadataFile.load(p.join(info.root, DesignerMetadataFile.fileName))) {
      final WidgetDefinition? existing = _byId[override.id] ?? _byId['project:${override.className}'];
      _byId[existing?.id ?? override.id] = existing == null
          ? override
          : existing.copyWith(
              category: override.category,
              displayName: override.displayName,
              template: override.template,
              constCapable: override.constCapable,
              icon: override.icon,
              description: override.description,
              defaultSlot: override.defaultSlot,
              wrapTemplate: override.wrapTemplate,
              importantProperties: override.importantProperties,
              hiddenProperties: override.hiddenProperties,
              requiredInputs: override.template != null ? const <RequiredInput>[] : null,
              designTimeArguments: override.designTimeArguments.isEmpty ? null : override.designTimeArguments,
            );
    }
  }

  Future<void> _ensureLoaded() async {
    if (!_loaded) await refresh();
  }

  Future<List<WidgetDefinition>> all() async {
    await _ensureLoaded();
    return _byId.values.toList();
  }

  Future<WidgetDefinition> require(String id) async {
    await _ensureLoaded();
    final WidgetDefinition? definition = _byId[id];
    if (definition == null) throw EngineException('unknownWidget', 'No widget definition with id $id');
    return definition;
  }

  /// First definition for [className] (used to find wrap templates / slots
  /// for widgets that already exist in source).
  Future<WidgetDefinition?> forClass(String className) async {
    await _ensureLoaded();
    for (final WidgetDefinition d in _byId.values) {
      if (d.className == className && d.constructor == null) return d;
    }
    return null;
  }

  /// Runs analyzer autodiscovery for one package and registers the results.
  Future<List<WidgetDefinition>> discoverPackage(String package) async {
    await _ensureLoaded();
    final PackageWidgetProvider? provider = packages;
    if (provider == null) return const <WidgetDefinition>[];
    final List<WidgetDefinition> found = _discoveredPackages[package] ??= await provider.discover(package);
    for (final WidgetDefinition d in found) {
      _byId.putIfAbsent(d.id, () => d);
    }
    return found;
  }

  /// Wrappers offered by "Wrap with…".
  Future<List<WidgetDefinition>> wrappers() async =>
      (await all()).where((WidgetDefinition d) => d.wrapTemplate != null).toList();

  /// Palette payload.
  Future<Map<String, Object?>> toJson() async {
    final List<WidgetDefinition> definitions = await all();
    final ProjectInfo? info = project;
    return <String, Object?>{
      'widgets': <Map<String, Object?>>[for (final WidgetDefinition d in definitions) d.toJson()],
      'packages': <Map<String, Object?>>[
        for (final String package in info?.thirdPartyDependencies ?? const <String>[])
          <String, Object?>{
            'name': package,
            'version': info!.dependencies[package],
            'discovered': _discoveredPackages.containsKey(package),
            'resolved': info.packages.containsKey(package),
          },
      ],
    };
  }

  /// Registry with the standard providers for [project].
  static WidgetRegistry standard({required ProjectInfo project, required ProjectWidgetProvider projectWidgets, required PackageWidgetProvider packages}) {
    return WidgetRegistry(
      providers: <WidgetProvider>[
        const SdkCatalogProvider(),
        projectWidgets,
        PreviewAnnotationProvider(workspace: projectWidgets.workspace, project: project),
        packages,
      ],
      packages: packages,
      project: project,
    );
  }
}
