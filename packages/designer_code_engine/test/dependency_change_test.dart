import 'dart:convert';
import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_support.dart';

/// A package resolved while the engine is running (the user or an agent
/// added it to the pubspec, then `pub get` ran) becomes visible to the
/// analyzer and is profiled — no restart, no configuration.
void main() {
  late Directory temp;
  late DesignerCodeEngine engine;
  late String originalPubspec;
  late String originalConfig;
  late String providersFile;

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('fd_deps_');
    final String fixture = EngineFixture.root;
    for (final String file in <String>['pubspec.yaml', 'pubspec.lock', 'flutter_designer.yaml', p.join('.dart_tool', 'package_config.json')]) {
      File(p.join(temp.path, file))
        ..createSync(recursive: true)
        ..writeAsStringSync(File(p.join(fixture, file)).readAsStringSync());
    }
    for (final FileSystemEntity f in Directory(p.join(fixture, 'lib')).listSync(recursive: true)) {
      if (f is File) {
        File(p.join(temp.path, p.relative(f.path, from: fixture)))
          ..createSync(recursive: true)
          ..writeAsStringSync(f.readAsStringSync());
      }
    }
    originalPubspec = File(p.join(temp.path, 'pubspec.yaml')).readAsStringSync();
    originalConfig = File(p.join(temp.path, '.dart_tool', 'package_config.json')).readAsStringSync();
    providersFile = File(p.join(temp.path, 'lib', 'app_providers.dart')).readAsStringSync();

    // "Before": get_it is not a dependency yet.
    File(p.join(temp.path, 'pubspec.yaml')).writeAsStringSync(originalPubspec.replaceFirst(RegExp(r'^  get_it:.*\n', multiLine: true), ''));
    final Map<String, Object?> config = jsonDecode(originalConfig) as Map<String, Object?>;
    config['packages'] = <Object?>[
      for (final Object? package in config['packages']! as List<Object?>)
        if ((package! as Map)['name'] != 'get_it') package,
    ];
    File(p.join(temp.path, '.dart_tool', 'package_config.json')).writeAsStringSync(jsonEncode(config));
    File(p.join(temp.path, 'lib', 'app_providers.dart')).writeAsStringSync(
      providersFile.replaceFirst("import 'package:get_it/get_it.dart';\n", '').replaceFirst('  GetIt.I.registerSingleton<Repositorio>(Repositorio());\n', ''),
    );
    engine = DesignerCodeEngine.open(projectRoot: temp.path);
  });

  tearDownAll(() async {
    await engine.dispose();
    temp.deleteSync(recursive: true);
  });

  Map<String, Object?>? profile(List<Map<String, Object?>> profiles, String name) {
    for (final Map<String, Object?> p in profiles) {
      if (p['name'] == name) return p;
    }
    return null;
  }

  test('a package resolved while the engine runs is analyzed and profiled', () async {
    final List<Map<String, Object?>> before = await engine.packageProfiles();
    expect(profile(before, 'get_it'), isNull);
    expect(profile(before, 'provider'), isNotNull);

    // pub get ran: pubspec, package_config and the code using the package.
    File(p.join(temp.path, 'pubspec.yaml')).writeAsStringSync(originalPubspec);
    File(p.join(temp.path, '.dart_tool', 'package_config.json')).writeAsStringSync(originalConfig);
    File(p.join(temp.path, 'lib', 'app_providers.dart')).writeAsStringSync(providersFile);
    await engine.filesChanged(<String>[
      p.join(temp.path, 'pubspec.yaml'),
      p.join(temp.path, '.dart_tool', 'package_config.json'),
      p.join(temp.path, 'lib', 'app_providers.dart'),
    ]);

    final Map<String, Object?> getIt = profile(await engine.packageProfiles(), 'get_it')!;
    expect(getIt['direct'], isTrue);
    final Map<String, Object?> state = getIt['state']! as Map<String, Object?>;
    expect(state['lookups'], contains('GetIt.I.get<T>()'));
    expect(state['registered'], contains('Repositorio'));
    expect(PackageProfiles.summary(getIt), contains('app registers Repositorio'));
  });
}
