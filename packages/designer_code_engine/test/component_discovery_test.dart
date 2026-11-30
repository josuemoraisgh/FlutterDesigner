import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_support.dart';

/// Acceptance criterion §61 (auto discovery): a widget class created in the
/// project appears in the component index and palette with its file,
/// constructor, properties and inheritance — no registration — and follows
/// edits, renames and deletion. Runs on a temporary copy of the fixture.
void main() {
  late Directory temp;
  late DesignerCodeEngine engine;
  late String cardFile;

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('fd_components_');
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
    // §61 starts without the component.
    File(p.join(temp.path, 'lib', 'widgets', 'test_card.dart')).deleteSync();
    cardFile = p.join(temp.path, 'lib', 'components', 'test_card.dart');
    engine = DesignerCodeEngine.open(projectRoot: temp.path);
  });

  tearDownAll(() async {
    await engine.dispose();
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows may still hold a handle; the OS cleans temp later.
    }
  });

  Future<Map<String, Object?>?> component(String name) async {
    for (final Map<String, Object?> c in await engine.components()) {
      if (c['name'] == name) return c;
    }
    return null;
  }

  Future<WidgetDefinition?> paletteEntry(String name) async {
    for (final WidgetDefinition d in await engine.registry.all()) {
      if (d.className == name && d.source == WidgetSource.project) return d;
    }
    return null;
  }

  Future<void> write(String path, String content) async {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    await engine.filesChanged(<String>[path]);
  }

  test('a new component appears with file, constructor, properties and inheritance', () async {
    expect(await component('TestCard'), isNull);
    await write(cardFile, '''
import 'package:material_ui/material_ui.dart';

class TestCard extends StatelessWidget {
  const TestCard({super.key, this.titulo = 'Teste'});

  final String titulo;

  @override
  Widget build(BuildContext context) => Card(child: Text(titulo));
}
''');
    final Map<String, Object?>? card = await component('TestCard');
    expect(card, isNotNull);
    expect(p.normalize(card!['file']! as String), p.normalize(cardFile));
    expect(card['line'], 3);
    expect(card['supertypes'], <String>['StatelessWidget']);
    expect(card['kind'], 'component');
    expect(card['previewable'], isTrue);
    expect(card['required'], isEmpty);

    final WidgetDefinition? palette = await paletteEntry('TestCard');
    expect(palette, isNotNull, reason: 'in the palette too');
    expect(palette!.location!.line, 3);
    expect(card['parameters'], <Object?>[
      <String, Object?>{'name': 'titulo', 'type': 'String', 'required': false, 'named': true, 'default': "'Teste'"},
    ]);
  });

  test('indirect inheritance: a widget extending a project base class (§4)', () async {
    await write(p.join(temp.path, 'lib', 'components', 'base_card.dart'), '''
import 'package:material_ui/material_ui.dart';

abstract class BaseCard extends StatelessWidget {
  const BaseCard({super.key});

  Widget content(BuildContext context);

  @override
  Widget build(BuildContext context) => Card(child: content(context));
}

class PromoCard extends BaseCard {
  const PromoCard({super.key, required this.oferta});

  final String oferta;

  @override
  Widget content(BuildContext context) => Text(oferta);
}
''');
    final Map<String, Object?>? promo = await component('PromoCard');
    expect(promo, isNotNull);
    expect(promo!['supertypes'], <String>['BaseCard', 'StatelessWidget']);
    expect(promo['required'], <Object?>[<String, Object?>{'name': 'oferta', 'type': 'String'}]);
    expect(await component('BaseCard'), isNull, reason: 'abstract: not runnable');
  });

  test('a constructor change updates the index (§53)', () async {
    await write(cardFile, '''
import 'package:material_ui/material_ui.dart';

class TestCard extends StatelessWidget {
  const TestCard({super.key, required this.titulo, required this.valor});

  final String titulo;
  final double valor;

  @override
  Widget build(BuildContext context) => Card(child: Text('\$titulo \$valor'));
}
''');
    final Map<String, Object?>? card = await component('TestCard');
    expect(card!['required'], <Object?>[
      <String, Object?>{'name': 'titulo', 'type': 'String'},
      <String, Object?>{'name': 'valor', 'type': 'double'},
    ]);
    final Map<String, Object?> host = await engine.generateComponentHost(ComponentHostRequest(file: cardFile, name: 'TestCard'));
    expect(host['ok'], isTrue, reason: '$host');
    expect(host['content'], matches(RegExp(r"p\d\.TestCard\(titulo: 'Titulo', valor: 1\.0\)")));
  });

  test('a base class edited elsewhere re-analyzes only what depends on it (§6)', () async {
    final ProjectWidgetProvider provider = ProjectWidgetProvider(workspace: engine.workspace, project: engine.project);
    await provider.definitions();
    expect(provider.lastScan.analyzed, provider.lastScan.files, reason: 'first scan analyzes everything');
    await provider.definitions();
    expect(provider.lastScan.analyzed, 0, reason: 'nothing changed');

    final File touched = File(cardFile);
    touched.writeAsStringSync('${touched.readAsStringSync()}\n// edited\n');
    engine.workspace.filesChanged(<String>[cardFile]);
    await provider.definitions();
    expect(provider.lastScan.analyzed, 1);
  });

  test('a renamed class is followed (§54)', () async {
    final String content = File(cardFile).readAsStringSync().replaceAll('TestCard', 'NovoCard');
    await write(cardFile, content);
    expect(await component('TestCard'), isNull);
    expect(await component('NovoCard'), isNotNull);
    expect(await paletteEntry('TestCard'), isNull);
    expect(await paletteEntry('NovoCard'), isNotNull);
  });

  test('a deleted file removes its components (§55)', () async {
    File(cardFile).deleteSync();
    await engine.filesChanged(<String>[cardFile]);
    expect(await component('NovoCard'), isNull);
    expect(await paletteEntry('NovoCard'), isNull);
    expect(await component('PromoCard'), isNotNull, reason: 'other files untouched');
  });

  test('wrappers from flutter_designer.yaml give a component its dependencies (§30)', () async {
    final String samples = p.join(temp.path, 'lib', 'widgets', 'component_samples.dart');
    final String yaml = p.join(temp.path, 'flutter_designer.yaml');
    final String original = File(yaml).readAsStringSync();
    await write(yaml, '''
$original
wrappers:
  - wrap: "ChangeNotifierProvider<CartModel>(create: (_) => CartModel(), child: \$child)"
    imports:
      - package:provider/provider.dart
      - package:sample_app/state/cart_model.dart
''');
    final Map<String, Object?> r = await engine.generateComponentHost(ComponentHostRequest(file: samples, name: 'CarrinhoBadge'));
    expect(r['ok'], isTrue, reason: '$r');
    expect(r['wrappers'], 1);
    final String content = r['content']! as String;
    expect(content, contains("import 'package:provider/provider.dart';"));
    expect(content, matches(RegExp(r'ChangeNotifierProvider<CartModel>\(create: \(_\) => CartModel\(\), child: p\d\.CarrinhoBadge\(\)\)')));

    await write(yaml, '$original\nwrappers:\n  - wrap: "Inexistente(child: \$child)"\n');
    final Map<String, Object?> broken = await engine.generateComponentHost(ComponentHostRequest(file: samples, name: 'CarrinhoBadge'));
    expect(broken['ok'], isFalse);
    expect(broken['reason'], 'invalidHost');
    await write(yaml, original);
  });
}
