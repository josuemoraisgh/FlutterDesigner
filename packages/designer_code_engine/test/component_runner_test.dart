import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_support.dart';

/// Component Session hosts (§10–§30): one widget class run in isolation,
/// with design-time values for its required parameters, in a detected or
/// chosen environment — validated by the analyzer, never written to lib/.
void main() {
  late DesignerCodeEngine engine;
  late ComponentHostGenerator generator;
  final String samples = p.join(EngineFixture.root, 'lib', 'widgets', 'component_samples.dart');
  final String testCard = p.join(EngineFixture.root, 'lib', 'widgets', 'test_card.dart');

  setUpAll(() {
    engine = DesignerCodeEngine.open(projectRoot: EngineFixture.root);
    generator = ComponentHostGenerator(
      workspace: engine.workspace,
      project: engine.project,
      stateApis: (session) => BindingService.standard(engine.project).stateApis(session),
    );
  });
  tearDownAll(() => engine.dispose());

  Future<Map<String, Object?>> host(String file, String name, {String environment = 'auto', String? scenario, Map<String, String> arguments = const <String, String>{}}) =>
      generator.generate(ComponentHostRequest(file: file, name: name, environment: environment, scenario: scenario, arguments: arguments), write: false);

  Map<String, Object?> argument(Map<String, Object?> result, String name) =>
      ((result['arguments']! as Map<String, Object?>)[name]! as Map<String, Object?>);

  test('TestCard: a Material host with the designer binding, validated', () async {
    final Map<String, Object?> r = await host(testCard, 'TestCard');
    expect(r['ok'], isTrue, reason: '$r');
    expect(r['kind'], 'component');
    expect(r['environment'], 'material');
    final String content = r['content']! as String;
    expect(content, contains("import 'package:sample_app/widgets/test_card.dart' as "));
    expect(content, contains("component: 'TestCard'"));
    expect(content, contains('designer.DesignerBinding.ensureInitialized('));
    expect(content, contains("import 'palette_previews.dart' as previews;"));
    expect(content, matches(RegExp(r'MaterialApp\(debugShowCheckedModeBanner: false, home: p\d\.Scaffold\(body: p\d\.Center\(child: p\d\.TestCard\(\)\)\)\)')));
    // Rebuilt on hot reload: the component is created inside build().
    expect(content, contains('class DesignerComponentHost extends'));
    expect(r['relativePath'], '.dart_tool/flutter_designer/component_main.dart');
  });

  test('required parameters get design-time values of every kind (§20/§21)', () async {
    final Map<String, Object?> r = await host(samples, 'ProdutoTile');
    expect(r['ok'], isTrue, reason: '$r');
    final Map<String, String> values = <String, String>{
      for (final MapEntry<String, Object?> e in (r['arguments']! as Map<String, Object?>).entries) e.key: (e.value! as Map)['value'] as String,
    };
    expect(values['produto'], 'Produto.exemplo', reason: 'static instance the class offers');
    expect(values['endereco'], "Endereco(rua: 'Rua das Flores', numero: 42)", reason: 'yaml factory wins over the constructor');
    expect(argument(r, 'endereco')['source'], 'generated');
    expect(values['titulo'], "'Titulo'");
    expect(values['quantidade'], '1');
    expect(values['ativo'], 'false');
    expect(values['cor'], 'const Color(0xFF2196F3)');
    expect(values['icone'], 'Icons.star');
    expect(values['status'], 'StatusPedido.aberto');
    expect(values['tags'], 'const []');
    expect(values['data'], 'DateTime(2026, 1, 1)');
    expect(values['onTap'], '() {}');
    expect(values['onQuantidade'], '(_) {}');
    expect(values['formatar'], "(_) => 'Formatar'");
    expect(values['leading'], 'const Placeholder()');
    expect(values.containsKey('subtitulo'), isFalse, reason: 'optional parameters keep their defaults');
    expect(r['missing'], isEmpty);
  });

  test('a model is built from its constructor when nothing else offers one', () async {
    final Map<String, Object?> r = await host(samples, 'ProdutoTile');
    expect(r['content'], matches(RegExp(r"p\d\.Endereco\(rua: 'Rua das Flores', numero: 42\)")));
    // Without the yaml factory the constructor is used (checked on Cliente's own args below).
    final Map<String, Object?> resumo = await host(samples, 'ClienteResumo');
    expect(resumo['ok'], isTrue, reason: '$resumo');
    expect(argument(resumo, 'cliente')['value'], 'previewCliente()', reason: "the project's Dart factory (§22)");
  });

  test('a parameter nothing can provide is reported, not invented (§19)', () async {
    final Map<String, Object?> r = await host(samples, 'FonteBadge');
    expect(r['ok'], isFalse);
    expect(r['reason'], 'missingArguments');
    expect(r['missing'], <String>['fonte: Fonte']);
    expect(r.containsKey('content'), isFalse);

    final Map<String, Object?> given = await host(samples, 'FonteBadge', arguments: <String, String>{'fonte': 'const FonteLocal()'});
    expect(given['ok'], isTrue, reason: '$given');
    expect(argument(given, 'fonte')['source'], 'designTimeData');
    expect(given['content'], matches(RegExp(r'p\d\.FonteBadge\(fonte: const p\d\.FonteLocal\(\)\)')));
  });

  test('a design-time value that does not compile is reported with the analyzer problems', () async {
    final Map<String, Object?> r = await host(samples, 'FonteBadge', arguments: <String, String>{'fonte': 'NaoExiste()'});
    expect(r['ok'], isFalse);
    expect(r['reason'], 'invalidHost');
    expect((r['problems']! as List<Object?>).join(), contains('NaoExiste'));
  });

  test('dependencies read from the tree are diagnosed (§29)', () async {
    final Map<String, Object?> r = await host(samples, 'CarrinhoBadge');
    expect(r['ok'], isTrue, reason: '$r');
    expect(r['requirements'], <Object?>[
      <String, Object?>{'type': 'CartModel', 'via': 'context.watch<CartModel>()', 'package': 'provider'},
    ]);
    final Map<String, Object?> plain = await host(testCard, 'TestCard');
    expect(plain['requirements'], isEmpty, reason: 'nothing to diagnose');

    // Project InheritedWidgets read with X.of(context) are diagnosed too; SDK ones (Theme.of) are not.
    final Map<String, Object?> empresa = await host(samples, 'EmpresaBadge');
    expect(empresa['requirements'], <Object?>[
      <String, Object?>{'type': 'Empresa', 'via': 'Empresa.of(context)', 'package': 'sample_app'},
    ]);
  });

  test("Application Context (§28): the app's own main() runs and the component is pushed over its navigator", () async {
    // Automatic: the component reads dependencies and no wrapper provides them.
    final Map<String, Object?> auto = await host(samples, 'CarrinhoBadge');
    expect(auto['ok'], isTrue, reason: '$auto');
    expect(auto['environment'], 'app');
    expect(auto['context'], 'application');
    expect(auto['page'], 'material');
    expect(auto['environmentReason'], contains('CartModel'));
    final String content = auto['content']! as String;
    expect(content, contains("import 'package:sample_app/main.dart' as app;"));
    expect(content, contains('componentPage: designerComponentPage,'));
    expect(content, contains('final Function entry = app.main;'));
    expect(content, matches(RegExp(r'designerComponentPage\(\) => p\d\.Scaffold\(body: p\d\.Center\(child: p\d\.CarrinhoBadge\(\)\)\);')));
    expect(content, isNot(contains('runApp(')), reason: "the app's main() calls runApp");
    expect(content, isNot(contains('MaterialApp')), reason: 'the app brings its own');

    // Requested explicitly, also for a component without dependencies; screens keep no extra Scaffold.
    final Map<String, Object?> card = await host(testCard, 'TestCard', environment: 'app');
    expect(card['ok'], isTrue, reason: '$card');
    expect(card['environmentReason'], 'requested');
    final Map<String, Object?> screen = await host(samples, 'PerfilPage', environment: 'app');
    expect(screen['content'], matches(RegExp(r"designerComponentPage\(\) => p\d\.PerfilPage\(usuario: 'Usuario'\);")));

    // Without the entrypoint: automatic falls back to an isolated host; explicit is an error.
    final Map<String, Object?> fallback = await generator.generate(
      ComponentHostRequest(file: samples, name: 'CarrinhoBadge', target: 'lib/nao_existe.dart'),
      write: false,
    );
    expect(fallback['environment'], 'material');
    expect(fallback['context'], 'isolated');
    await expectLater(
      generator.generate(ComponentHostRequest(file: samples, name: 'CarrinhoBadge', environment: 'app', target: 'lib/nao_existe.dart'), write: false),
      throwsA(isA<EngineException>().having((EngineException e) => e.code, 'code', 'targetNotFound')),
    );
  });

  test('a screen is hosted without an extra Scaffold (§25)', () async {
    final Map<String, Object?> r = await host(samples, 'PerfilPage');
    expect(r['ok'], isTrue, reason: '$r');
    expect(r['kind'], 'screen');
    final String content = r['content']! as String;
    expect(content, matches(RegExp(r"MaterialApp\(debugShowCheckedModeBanner: false, home: p\d\.PerfilPage\(usuario: 'Usuario'\)\)")));
    expect(content, isNot(contains('Scaffold(body:')));
  });

  test('environment: Cupertino detected, Minimal and Material on request (§27)', () async {
    final String ios = p.join(EngineFixture.root, 'lib', 'widgets', 'ios_row.dart');
    final Map<String, Object?> detected = await host(ios, 'IosRow');
    expect(detected['ok'], isTrue, reason: '$detected');
    expect(detected['environment'], 'cupertino');
    expect(detected['content'], contains('CupertinoApp(debugShowCheckedModeBanner: false, home: '));
    expect(detected['content'], contains('CupertinoPageScaffold(child: '));

    final Map<String, Object?> minimal = await host(testCard, 'TestCard', environment: 'minimal');
    expect(minimal['ok'], isTrue, reason: '$minimal');
    expect(minimal['content'], contains('WidgetsApp('));
    expect(minimal['content'], isNot(contains('MaterialApp')));

    final Map<String, Object?> material = await host(ios, 'IosRow', environment: 'material');
    expect(material['environment'], 'material');
    expect(material['ok'], isTrue, reason: '$material');

    await expectLater(host(testCard, 'TestCard', environment: 'nope'), throwsA(isA<EngineException>()));
    expect(detected['environments'], <String>['auto', 'material', 'cupertino', 'minimal', 'app']);
    expect(detected['context'], 'isolated');
  });

  test('scenarios: yaml designTimeData and @Preview functions (§23/§24/§46)', () async {
    final String cards = p.join(EngineFixture.root, 'lib', 'widgets', 'cliente_card.dart');
    final Map<String, Object?> pedido = await host(cards, 'PedidoTile');
    expect(<String>[for (final Object? s in pedido['scenarios']! as List<Object?>) (s! as Map)['name'] as String], <String>['Default', 'Código longo']);
    expect(argument(pedido, 'pedido')['value'], "const Pedido('P-001')");
    final Map<String, Object?> longo = await host(cards, 'PedidoTile', scenario: 'Código longo');
    expect(longo['ok'], isTrue, reason: '$longo');
    expect(argument(longo, 'pedido')['value'], "const Pedido('P-2026-000000123456')");

    final Map<String, Object?> cliente = await host(cards, 'ClienteCard');
    final List<Object?> scenarios = cliente['scenarios']! as List<Object?>;
    expect(scenarios.last, <String, Object?>{
      'name': 'Cliente card',
      'preview': <String, Object?>{'function': 'clienteCardPreview', 'library': 'package:sample_app/previews.dart'},
    });
    final Map<String, Object?> viaPreview = await host(cards, 'ClienteCard', scenario: 'Cliente card');
    expect(viaPreview['ok'], isTrue, reason: '$viaPreview');
    expect(viaPreview['content'], matches(RegExp(r'p\d\.clienteCardPreview\(\)')));
    await expectLater(host(cards, 'ClienteCard', scenario: 'nope'), throwsA(isA<EngineException>()));
  });

  test('a @Preview function runs as the component itself', () async {
    final Map<String, Object?> r = await host(p.join(EngineFixture.root, 'lib', 'previews.dart'), 'clienteCardPreview');
    expect(r['ok'], isTrue, reason: '$r');
    expect(r['kind'], 'preview');
    await expectLater(host(p.join(EngineFixture.root, 'lib', 'previews.dart'), 'helper'), throwsA(isA<EngineException>()));
    await expectLater(host(samples, 'Produto'), throwsA(isA<EngineException>()), reason: 'not a widget');
  });

  test('the engine writes only .dart_tool (host + palette previews), never lib/ (§13)', () async {
    List<String> libFiles() => <String>[
      for (final FileSystemEntity f in Directory(p.join(EngineFixture.root, 'lib')).listSync(recursive: true))
        if (f is File) '${f.path}:${f.lengthSync()}',
    ]..sort();
    final List<String> before = libFiles();
    final Map<String, Object?> r = await engine.generateComponentHost(ComponentHostRequest(file: 'lib/widgets/test_card.dart', name: 'TestCard'));
    expect(r['ok'], isTrue, reason: '$r');
    expect(libFiles(), before);
    final File written = File(p.join(EngineFixture.root, '.dart_tool', 'flutter_designer', 'component_main.dart'));
    expect(written.readAsStringSync(), r['content']);
    expect(File(p.join(EngineFixture.root, '.dart_tool', 'flutter_designer', 'palette_previews.dart')).existsSync(), isTrue);
    expect((r['previews']! as Map)['count'], greaterThan(0));
    expect(r['runtimeDependencyPresent'], isFalse);

    // Not buildable: nothing written.
    written.writeAsStringSync('// previous');
    final Map<String, Object?> missing = await engine.generateComponentHost(ComponentHostRequest(file: samples, name: 'FonteBadge'));
    expect(missing['ok'], isFalse);
    expect(written.readAsStringSync(), '// previous');
  });

  test('component index: file, line, kind, inheritance, inputs, previewability (§8)', () async {
    final List<Map<String, Object?>> all = await engine.components();
    Map<String, Object?> named(String n) => all.firstWhere((Map<String, Object?> c) => c['name'] == n);
    final Map<String, Object?> card = named('TestCard');
    expect(p.normalize(card['file']! as String), p.normalize(testCard));
    expect(card['line'], 4);
    expect(card['kind'], 'component');
    expect(card['supertypes'], <String>['StatelessWidget']);
    expect(card['previewable'], isTrue);
    expect(card['package'], 'sample_app');
    expect(named('PerfilPage')['kind'], 'screen');
    expect(named('FonteBadge')['previewable'], isFalse);
    expect(named('FonteBadge')['missing'], <String>['fonte: Fonte']);
    expect(named('PedidoTile')['previewable'], isTrue, reason: 'yaml designTimeData');
    expect(named('PedidoTile')['scenarios'], <String>['Default', 'Código longo']);
    expect(named('ProdutoTile')['required'], hasLength(14));
    expect((named('ProdutoTile')['required']! as List<Object?>).first, <String, Object?>{'name': 'produto', 'type': 'Produto'});
    expect(all.where((Map<String, Object?> c) => c['name'] == 'Card'), isEmpty, reason: 'SDK widgets are not project components');
    expect(all.where((Map<String, Object?> c) => (c['name']! as String).startsWith('_')), isEmpty);

    // Search (§9): name, file, kind.
    expect((await engine.components(query: 'perfil')).map((Map<String, Object?> c) => c['name']), <String>['PerfilPage']);
    expect((await engine.components(query: 'ios_row')).map((Map<String, Object?> c) => c['name']), <String>['IosRow']);
    expect((await engine.components(query: 'screen')).map((Map<String, Object?> c) => c['name']), contains('PerfilPage'));
  });
}
