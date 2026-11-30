import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../engine_exception.dart';

/// A resolved package from `.dart_tool/package_config.json`.
class PackageLocation {
  const PackageLocation({required this.name, required this.root, required this.libRoot});

  final String name;

  /// Absolute directory of the package.
  final String root;

  /// Absolute `lib/` directory (packageUri).
  final String libRoot;
}

/// Facts about the Flutter project read from `pubspec.yaml` and the package
/// configuration. Immutable snapshot; reload after `pub get`.
class ProjectInfo {
  ProjectInfo({
    required this.root,
    required this.name,
    required this.dependencies,
    required this.devDependencies,
    required this.assets,
    required this.fonts,
    required this.usesMaterialDesign,
    required this.packages,
    this.sdkConstraint,
    this.lockedVersions = const <String, String>{},
  });

  /// Reads [root]/pubspec.yaml (+ package_config.json when present).
  factory ProjectInfo.load(String root) {
    final String projectRoot = p.normalize(p.absolute(root));
    final File pubspecFile = File(p.join(projectRoot, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      throw EngineException('notAFlutterProject', 'No pubspec.yaml in $projectRoot');
    }
    final Object? yaml = loadYaml(pubspecFile.readAsStringSync());
    if (yaml is! YamlMap) throw EngineException('invalidPubspec', 'pubspec.yaml is not a map');

    Map<String, String> deps(Object? section) {
      if (section is! YamlMap) return const <String, String>{};
      return <String, String>{
        for (final MapEntry<dynamic, dynamic> e in section.entries) '${e.key}': _describeDependency(e.value),
      };
    }

    final Object? flutter = yaml['flutter'];
    final List<String> assetEntries = <String>[
      if (flutter is YamlMap && flutter['assets'] is YamlList)
        for (final Object? a in flutter['assets'] as YamlList)
          if (a is String) a else if (a is YamlMap && a['path'] is String) a['path'] as String,
    ];
    final List<Map<String, Object?>> fonts = <Map<String, Object?>>[
      if (flutter is YamlMap && flutter['fonts'] is YamlList)
        for (final Object? f in flutter['fonts'] as YamlList)
          if (f is YamlMap)
            <String, Object?>{
              'family': f['family'],
              'assets': <Object?>[
                if (f['fonts'] is YamlList)
                  for (final Object? font in f['fonts'] as YamlList)
                    if (font is YamlMap) font['asset'],
              ],
            },
    ];
    final Object? environment = yaml['environment'];

    return ProjectInfo(
      root: projectRoot,
      name: '${yaml['name']}',
      sdkConstraint: environment is YamlMap ? environment['sdk']?.toString() : null,
      dependencies: deps(yaml['dependencies']),
      devDependencies: deps(yaml['dev_dependencies']),
      assets: _expandAssets(projectRoot, assetEntries),
      fonts: fonts,
      usesMaterialDesign: flutter is YamlMap && flutter['uses-material-design'] == true,
      packages: _readPackageConfig(projectRoot),
      lockedVersions: _readLockedVersions(projectRoot),
    );
  }

  /// `name -> version` resolved in pubspec.lock (empty when absent).
  static Map<String, String> _readLockedVersions(String root) {
    final File lock = File(p.join(root, 'pubspec.lock'));
    if (!lock.existsSync()) return const <String, String>{};
    try {
      final Object? yaml = loadYaml(lock.readAsStringSync());
      final Object? packages = yaml is YamlMap ? yaml['packages'] : null;
      if (packages is! YamlMap) return const <String, String>{};
      return <String, String>{
        for (final MapEntry<dynamic, dynamic> e in packages.entries)
          if (e.value is YamlMap && (e.value as YamlMap)['version'] != null) '${e.key}': '${(e.value as YamlMap)['version']}',
      };
    } on YamlException {
      return const <String, String>{};
    }
  }

  final String root;
  final String name;
  final String? sdkConstraint;
  final Map<String, String> dependencies;
  final Map<String, String> devDependencies;

  /// Asset files relative to [root], with `/` separators.
  final List<String> assets;
  final List<Map<String, Object?>> fonts;
  final bool usesMaterialDesign;
  final Map<String, PackageLocation> packages;

  /// Versions resolved in pubspec.lock (recipes can target API versions).
  final Map<String, String> lockedVersions;

  /// Packages that ship with or are part of the Flutter SDK families; they are
  /// shown under "Flutter SDK", not under "Packages".
  static const Set<String> sdkFamilyPackages = <String>{
    'flutter',
    'flutter_test',
    'flutter_localizations',
    'flutter_web_plugins',
    'integration_test',
    'material_ui',
    'cupertino_ui',
    'cupertino_icons',
    'flutter_lints',
    'lints',
    'flutter_designer_runtime',
  };

  bool dependsOn(String package) => dependencies.containsKey(package) || devDependencies.containsKey(package);

  /// Direct, non-SDK runtime dependencies (candidates for the palette).
  List<String> get thirdPartyDependencies =>
      dependencies.keys.where((String d) => !sdkFamilyPackages.contains(d)).toList()..sort();

  Map<String, Object?> toJson() => <String, Object?>{
    'root': root,
    'name': name,
    'sdkConstraint': sdkConstraint,
    'dependencies': dependencies,
    'devDependencies': devDependencies,
    'thirdPartyDependencies': thirdPartyDependencies,
    'assets': assets,
    'fonts': fonts,
    'usesMaterialDesign': usesMaterialDesign,
    'usesMaterialUiPackage': dependsOn('material_ui'),
    'usesCupertinoUiPackage': dependsOn('cupertino_ui'),
    'hasDesignerRuntime': dependsOn('flutter_designer_runtime'),
    'packagesResolved': packages.isNotEmpty,
  };

  static String _describeDependency(Object? value) {
    if (value == null) return 'any';
    if (value is String) return value;
    if (value is YamlMap) {
      if (value['sdk'] != null) return 'sdk:${value['sdk']}';
      if (value['path'] != null) return 'path:${value['path']}';
      if (value['git'] != null) return 'git';
      if (value['version'] != null) return '${value['version']}';
      if (value['hosted'] != null) return 'hosted';
    }
    return '$value';
  }

  static List<String> _expandAssets(String root, List<String> entries) {
    final Set<String> files = <String>{};
    for (final String entry in entries) {
      final String absolute = p.join(root, entry);
      if (entry.endsWith('/')) {
        final Directory dir = Directory(absolute);
        if (!dir.existsSync()) continue;
        for (final FileSystemEntity e in dir.listSync()) {
          if (e is File) files.add(p.relative(e.path, from: root).replaceAll(r'\', '/'));
        }
      } else if (File(absolute).existsSync()) {
        files.add(entry);
      }
    }
    return files.toList()..sort();
  }

  static Map<String, PackageLocation> _readPackageConfig(String root) {
    final File config = File(p.join(root, '.dart_tool', 'package_config.json'));
    if (!config.existsSync()) return const <String, PackageLocation>{};
    final Object? json = jsonDecode(config.readAsStringSync());
    if (json is! Map || json['packages'] is! List) return const <String, PackageLocation>{};
    final Uri base = config.parent.uri;
    final Map<String, PackageLocation> result = <String, PackageLocation>{};
    for (final Object? entry in json['packages'] as List<Object?>) {
      if (entry is! Map) continue;
      final Object? name = entry['name'];
      final Object? rootUri = entry['rootUri'];
      if (name is! String || rootUri is! String) continue;
      final Uri rootResolved = base.resolve(rootUri.endsWith('/') ? rootUri : '$rootUri/');
      final Uri libResolved = rootResolved.resolve((entry['packageUri'] as String?) ?? 'lib/');
      result[name] = PackageLocation(
        name: name,
        root: p.normalize(rootResolved.toFilePath()),
        libRoot: p.normalize(libResolved.toFilePath()),
      );
    }
    return result;
  }
}
