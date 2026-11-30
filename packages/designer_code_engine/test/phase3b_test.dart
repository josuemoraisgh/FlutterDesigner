import 'package:test/test.dart';

import 'phase2_test.dart' show has;
import 'test_support.dart';

void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  const String material = "import 'package:material_ui/material_ui.dart';";
  Map<String, Object?> loc(String s, String n) => EngineFixture.loc(s, n);

  group('convertWidget', () {
    test('Row <-> Column keeps every argument', () async {
      final String source = screenFile(material, "Row(mainAxisAlignment: MainAxisAlignment.end, children: [const Text('a')])");
      final Map<String, Object?> d = await f.describe(source, 'Row(');
      expect((d['node']! as Map<String, Object?>)['conversions'], contains('Column'));
      final String out = await f.apply(source, 'convertWidget', <String, Object?>{'target': loc(source, 'Row('), 'to': 'Column'});
      expect(out, has("Column(mainAxisAlignment: MainAxisAlignment.end, children: [const Text('a')])"));
    });

    test('static <-> implicitly animated adds/removes animation arguments', () async {
      final String source = screenFile(material, 'Container(width: 100, color: Colors.red)');
      final String animated = await f.apply(source, 'convertWidget', <String, Object?>{'target': loc(source, 'Container('), 'to': 'AnimatedContainer'});
      expect(animated, has('AnimatedContainer(width: 100, color: Colors.red, duration: const Duration(milliseconds: 300))'));
      final String back = await f.apply(animated, 'convertWidget', <String, Object?>{'target': loc(animated, 'AnimatedContainer('), 'to': 'Container'});
      expect(back, has('Container(width: 100, color: Colors.red)'));
    });

    test('button kinds keep onPressed and child', () async {
      final String source = screenFile(material, "ElevatedButton(onPressed: salvar, child: const Text('Salvar'))");
      final String out = await f.apply(source, 'convertWidget', <String, Object?>{'target': loc(source, 'ElevatedButton('), 'to': 'OutlinedButton'});
      expect(out, has("OutlinedButton(onPressed: salvar, child: const Text('Salvar'))"));
      final Map<String, Object?> refused = await f.edit(source, 'convertWidget', <String, Object?>{'target': loc(source, 'ElevatedButton('), 'to': 'Stack'});
      expect(refused['code'], 'noConversion');
    });
  });

  group('navigation', () {
    test('routes are discovered from MaterialApp.routes and GoRoute', () {
      final List<Object?> routes = f.engine.routes()['routes']! as List<Object?>;
      final List<String?> paths = <String?>[for (final Object? r in routes) (r! as Map<String, Object?>)['path'] as String?];
      expect(paths, containsAll(<String>['/clientes', '/pedidos', '/detalhes']));
    });

    test('navigateNamed generates pushNamed; go_router without the package is rejected safely', () async {
      final String source = screenFile(material, "TextButton(onPressed: null, child: const Text('Ir'))");
      final String out = await f.apply(source, 'setEventAction', <String, Object?>{
        'target': loc(source, 'TextButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'navigateNamed', 'route': '/clientes'},
      });
      expect(out, has("onPressed: () => Navigator.of(context).pushNamed('/clientes')"));
      final Map<String, Object?> go = await f.edit(source, 'setEventAction', <String, Object?>{
        'target': loc(source, 'TextButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'goRoute', 'route': '/detalhes'},
      });
      expect(go['status'], 'rejected', reason: 'go_router is not a dependency of the fixture');
    });
  });

  test('design-time data enables previews and suggests values, never inserts silently', () async {
    final List<Map<String, Object?>> widgets = ((await f.engine.palette())['widgets']! as List<Object?>).cast<Map<String, Object?>>();
    final Map<String, Object?> pedido = widgets.firstWhere((Map<String, Object?> w) => w['id'] == 'project:PedidoTile');
    expect(pedido['hasPreview'], isTrue);
    final Map<String, Object?> input = (pedido['requiredInputs']! as List<Object?>).single! as Map<String, Object?>;
    expect(input['suggestion'], "const Pedido('P-001')");
    final Map<String, Object?> previews = await f.engine.generatePreviews();
    expect(previews['ids'], contains('project:PedidoTile'));
    expect(previews['dropped'], isEmpty, reason: '${previews['problems']}');

    final String source = screenFile(material, 'Column(children: [])');
    final Map<String, Object?> refused = await f.edit(source, 'insertWidget', <String, Object?>{
      'parent': loc(source, 'Column('),
      'widget': <String, Object?>{'definitionId': 'project:PedidoTile'},
    });
    expect(refused['code'], 'requiresInput');
  });
}
