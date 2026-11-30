import 'dart:io';

import 'package:analyzer/dart/element/element.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../../project/project_info.dart';

/// Which resolved package depends on which (from each package's own
/// pubspec), so APIs of related packages can be paired without knowing
/// them: `flutter_bloc` depends on `provider`, `flutter_mobx` on `mobx`,
/// `signals_flutter` (transitively) on `preact_signals`.
class PackageGraph {
  PackageGraph._(this.project, this._dependencies);

  factory PackageGraph.load(ProjectInfo project) {
    final Map<String, Set<String>> dependencies = <String, Set<String>>{};
    for (final PackageLocation package in project.packages.values) {
      final File pubspec = File(p.join(package.root, 'pubspec.yaml'));
      final Set<String> deps = <String>{};
      if (pubspec.existsSync()) {
        try {
          final Object? yaml = loadYaml(pubspec.readAsStringSync());
          final Object? section = yaml is YamlMap ? yaml['dependencies'] : null;
          if (section is YamlMap) deps.addAll(section.keys.map((Object? k) => '$k'));
        } on YamlException {
          // unreadable pubspec: no edges
        }
      }
      dependencies[package.name] = deps;
    }
    return PackageGraph._(project, dependencies);
  }

  final ProjectInfo project;
  final Map<String, Set<String>> _dependencies;
  final Map<String, Set<String>> _closure = <String, Set<String>>{};

  /// Packages [package] depends on, transitively.
  Set<String> dependenciesOf(String package) => _closure.putIfAbsent(package, () {
    final Set<String> seen = <String>{};
    final List<String> queue = <String>[...?_dependencies[package]];
    while (queue.isNotEmpty) {
      final String next = queue.removeLast();
      if (seen.add(next)) queue.addAll(_dependencies[next] ?? const <String>{});
    }
    return seen;
  });

  /// The same package, or one depends on the other.
  bool related(String a, String b) => a == b || dependenciesOf(a).contains(b) || dependenciesOf(b).contains(a);

  /// Third-party: neither the project, nor the Flutter SDK, nor what the SDK
  /// itself depends on (`listen`, `material_ui`, `collection`, `meta`…).
  bool isThirdParty(String? package) =>
      package != null &&
      package != project.name &&
      package != 'flutter' &&
      !ProjectInfo.sdkFamilyPackages.contains(package) &&
      !dependenciesOf('flutter').contains(package);

  static String? packageOf(Element element) => packageOfUri(element.library?.uri.toString());

  static String? packageOfUri(String? uri) => uri == null ? null : RegExp(r'^package:([^/]+)/').firstMatch(uri)?.group(1);
}
