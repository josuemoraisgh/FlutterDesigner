import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

import '../../engine_exception.dart';
import '../../project/project_info.dart';
import 'builtin_recipes.dart';
import 'state_recipe.dart';

/// The state recipes active for a project: built-in ones, then those
/// shipped by direct dependencies in their own `flutter_designer.yaml`, then
/// the project's — later sources override earlier ones by `id`;
/// `enabled: false` removes a recipe. Only recipes whose packages the
/// project depends on stay active.
class RecipeCatalog {
  RecipeCatalog._(this.recipes, this.problems);

  factory RecipeCatalog.load(ProjectInfo project) {
    final Map<String, StateRecipe> byId = <String, StateRecipe>{};
    final List<String> problems = <String>[];
    void merge(String yaml, String origin) {
      final Object? document;
      try {
        document = loadYaml(yaml);
      } on YamlException catch (e) {
        problems.add('$origin: ${e.message}');
        return;
      }
      final Object? list = document is Map ? document['state'] : null;
      if (list is! List) return;
      for (final Object? entry in list) {
        if (entry is Map && entry['enabled'] == false && entry['id'] is String) {
          byId.remove(entry['id']);
          continue;
        }
        try {
          final StateRecipe recipe = StateRecipe.fromYaml(entry, origin: origin);
          byId[recipe.id] = recipe;
        } on EngineException catch (e) {
          problems.add('$origin: ${e.message}');
        }
      }
    }

    merge(builtinRecipesYaml, 'built-in');
    for (final String dependency in <String>[...project.dependencies.keys, ...project.devDependencies.keys]..sort()) {
      final PackageLocation? location = project.packages[dependency];
      if (location == null) continue;
      final File file = File(p.join(location.root, 'flutter_designer.yaml'));
      if (file.existsSync()) merge(file.readAsStringSync(), 'package:$dependency');
    }
    final File own = File(p.join(project.root, 'flutter_designer.yaml'));
    if (own.existsSync()) merge(own.readAsStringSync(), 'project');

    bool versionsMatch(StateRecipe r) => r.versions.entries.every((MapEntry<String, String> e) {
      final String? locked = project.lockedVersions[e.key];
      if (locked == null) return true; // unknown: do not exclude
      try {
        return VersionConstraint.parse(e.value).allows(Version.parse(locked));
      } on FormatException {
        return false;
      }
    });
    bool enabled(StateRecipe r) => (r.packages.contains('flutter') || r.packages.any(project.dependsOn)) && versionsMatch(r);
    return RecipeCatalog._(<StateRecipe>[for (final StateRecipe r in byId.values) if (enabled(r)) r], problems);
  }

  final List<StateRecipe> recipes;

  /// Invalid recipes (reported, never fatal).
  final List<String> problems;


}
