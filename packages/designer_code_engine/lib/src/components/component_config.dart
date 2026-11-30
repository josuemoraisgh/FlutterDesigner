import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// A named set of design-time arguments for one component (§23/§24).
class ComponentScenario {
  const ComponentScenario({required this.name, this.arguments = const <String, String>{}, this.preview});

  final String name;

  /// Parameter name → Dart expression.
  final Map<String, String> arguments;

  /// `@Preview` function that builds this scenario (Flutter's official
  /// annotation), with the library declaring it.
  final ({String function, String library})? preview;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    if (arguments.isNotEmpty) 'arguments': arguments,
    if (preview != null) 'preview': <String, Object?>{'function': preview!.function, 'library': preview!.library},
  };
}

/// Code put around every previewed component (§30): `template` contains
/// `$child`; [imports] are emitted as plain imports so the expression is
/// written as ordinary Dart.
class HostWrapper {
  const HostWrapper({required this.template, this.imports = const <String>[]});

  final String template;
  final List<String> imports;
}

/// Optional per-component settings in `flutter_designer.yaml` (§31: the
/// designer works without them; they refine what it guessed).
///
/// ```yaml
/// factories:                      # design-time instances per type (§22)
///   Cliente: "Cliente(id: 1, nome: 'João Silva')"
/// wrappers:                       # around every component (§30)
///   - wrap: "ProviderScope(child: $child)"
///     imports: [package:flutter_riverpod/flutter_riverpod.dart]
/// widgets:
///   - class: ClienteCard
///     environment: material       # material | cupertino | minimal | app
///     designTimeData:             # the default scenario
///       cliente: "Cliente(id: 1, nome: 'Ana')"
///     scenarios:                  # more scenarios (§24)
///       - name: Nome longo
///         designTimeData:
///           cliente: "Cliente(id: 2, nome: 'Maria Aparecida dos Santos')"
/// ```
class ComponentConfig {
  const ComponentConfig({
    this.factories = const <String, String>{},
    this.wrappers = const <HostWrapper>[],
    this.environments = const <String, String>{},
    this.defaults = const <String, Map<String, String>>{},
    this.scenarios = const <String, List<ComponentScenario>>{},
  });

  static const ComponentConfig empty = ComponentConfig();

  static ComponentConfig load(String projectRoot) {
    final File file = File(p.join(projectRoot, 'flutter_designer.yaml'));
    if (!file.existsSync()) return empty;
    final Object? yaml;
    try {
      yaml = loadYaml(file.readAsStringSync());
    } on YamlException {
      return empty;
    }
    if (yaml is! YamlMap) return empty;
    Map<String, String> strings(Object? map) => <String, String>{
      if (map is YamlMap)
        for (final MapEntry<dynamic, dynamic> e in map.entries) '${e.key}': '${e.value}',
    };
    final List<HostWrapper> wrappers = <HostWrapper>[];
    if (yaml['wrappers'] is YamlList) {
      for (final Object? w in yaml['wrappers'] as YamlList) {
        if (w is String && w.contains(r'$child')) wrappers.add(HostWrapper(template: w));
        if (w is YamlMap && w['wrap'] is String && (w['wrap'] as String).contains(r'$child')) {
          wrappers.add(HostWrapper(
            template: w['wrap'] as String,
            imports: <String>[if (w['imports'] is YamlList) for (final Object? i in w['imports'] as YamlList) '$i'],
          ));
        }
      }
    }
    final Map<String, String> environments = <String, String>{};
    final Map<String, Map<String, String>> defaults = <String, Map<String, String>>{};
    final Map<String, List<ComponentScenario>> scenarios = <String, List<ComponentScenario>>{};
    if (yaml['widgets'] is YamlList) {
      for (final Object? entry in yaml['widgets'] as YamlList) {
        if (entry is! YamlMap || entry['class'] is! String) continue;
        final String name = entry['class'] as String;
        if (entry['environment'] is String) environments[name] = entry['environment'] as String;
        if (entry['designTimeData'] is YamlMap) defaults[name] = strings(entry['designTimeData']);
        if (entry['scenarios'] is YamlList) {
          scenarios[name] = <ComponentScenario>[
            for (final Object? s in entry['scenarios'] as YamlList)
              if (s is YamlMap && s['name'] is String)
                ComponentScenario(name: s['name'] as String, arguments: strings(s['designTimeData'])),
          ];
        }
      }
    }
    return ComponentConfig(
      factories: strings(yaml['factories']),
      wrappers: wrappers,
      environments: environments,
      defaults: defaults,
      scenarios: scenarios,
    );
  }

  final Map<String, String> factories;
  final List<HostWrapper> wrappers;
  final Map<String, String> environments;
  final Map<String, Map<String, String>> defaults;
  final Map<String, List<ComponentScenario>> scenarios;
}
