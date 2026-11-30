import 'package:test/test.dart';

import 'test_support.dart';

void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  const String imports = "import 'package:material_ui/material_ui.dart';";

  test('describes literal, enum, expression and callback properties', () async {
    final String source = screenFile(imports, '''
Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(width: 100, height: larguraCalculada(), color: Colors.blue, padding: const EdgeInsets.symmetric(horizontal: 8)),
        ElevatedButton(onPressed: salvar, child: const Text('Salvar')),
      ],
    )''').replaceFirst('void salvar() {}', 'void salvar() {}\n  double larguraCalculada() => 50;');

    final Map<String, Object?> container = await f.describe(source, 'Container(');
    final Map<String, Object?> node = container['node']! as Map<String, Object?>;
    expect(node['className'], 'Container');
    expect(node['kind'], 'static');
    expect((container['parent']! as Map<String, Object?>)['slot'], 'children');

    Map<String, Object?> prop(Map<String, Object?> d, String name) =>
        (d['properties']! as List<Object?>).cast<Map<String, Object?>>().firstWhere((Map<String, Object?> p) => p['name'] == name);

    final Map<String, Object?> width = prop(container, 'width');
    expect(width['editor'], 'double');
    expect(width['category'], 'Layout');
    expect(width['value'], containsPair('kind', 'literal'));
    expect((width['value']! as Map<String, Object?>)['value'], 100);

    final Map<String, Object?> height = prop(container, 'height');
    expect((height['value']! as Map<String, Object?>)['kind'], 'expression', reason: 'non-literal shown as fx');
    expect((height['value']! as Map<String, Object?>)['source'], 'larguraCalculada()');

    final Map<String, Object?> color = prop(container, 'color')['value']! as Map<String, Object?>;
    expect(color['kind'], 'colorRef');
    expect(color['ref'], 'Colors.blue');
    expect(color['argb'], isA<int>(), reason: 'constant evaluated for the swatch');

    final Map<String, Object?> padding = prop(container, 'padding')['value']! as Map<String, Object?>;
    expect(padding, containsPair('kind', 'edgeInsets'));
    expect(padding['left'], 8);
    expect(padding['top'], 0);

    final Map<String, Object?> column = await f.describe(source, 'Column(');
    final Map<String, Object?> alignment = prop(column, 'mainAxisAlignment');
    expect(alignment['editor'], 'enum');
    expect((alignment['hints']! as Map<String, Object?>)['values'], contains('spaceBetween'));
    expect((alignment['value']! as Map<String, Object?>)['value'], 'center');
    final Map<String, Object?> children = (column['slots']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .firstWhere((Map<String, Object?> s) => s['name'] == 'children');
    expect(children['kind'], 'list');
    expect((children['children']! as List<Object?>).length, 2);

    final Map<String, Object?> button = await f.describe(source, 'ElevatedButton(');
    final Map<String, Object?> onPressed = (button['events']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .firstWhere((Map<String, Object?> e) => e['name'] == 'onPressed');
    expect((onPressed['value']! as Map<String, Object?>)['kind'], 'methodRef');
    expect((onPressed['value']! as Map<String, Object?>)['method'], 'salvar');
  });

  test('marks loop/builder templates as generated and shows collection control flow', () async {
    final String source = screenFile(imports, '''
Column(
      children: [
        const Text('Header'),
        if (DateTime.now().year > 2000) const Text('Conditional'),
        for (final item in const ['a', 'b']) Text(item),
        ...List.generate(2, (i) => Text('\$i')),
      ],
    )''');
    final Map<String, Object?> forText = await f.describe(source, 'Text(item)');
    expect((forText['node']! as Map<String, Object?>)['kind'], 'generated');
    expect(forText['limitations'], isNotEmpty);
    final Map<String, Object?> conditional = await f.describe(source, "Text('Conditional')");
    expect((conditional['node']! as Map<String, Object?>)['kind'], 'conditional');

    final Map<String, Object?> column = await f.describe(source, 'Column(');
    final List<Object?> entries = ((column['slots']! as List<Object?>).single! as Map<String, Object?>)['children']! as List<Object?>;
    expect(entries.map((Object? e) => (e! as Map<String, Object?>)['kind']), <String>['widget', 'if', 'for', 'spread']);
  });

  test('outline nests widgets by parent and declaration', () async {
    final String source = screenFile(imports, "Scaffold(appBar: AppBar(title: const Text('T')), body: const Center(child: Text('B')))");
    final Map<String, Object?> outline = await f.engine.outline(EngineFixture.screen, content: source);
    final List<Object?> roots = outline['roots']! as List<Object?>;
    final Map<String, Object?> scaffold = roots.single! as Map<String, Object?>;
    expect(scaffold['className'], 'Scaffold');
    expect(scaffold['declaration'], 'build');
    final List<Object?> children = scaffold['children']! as List<Object?>;
    expect(children.map((Object? c) => (c! as Map<String, Object?>)['slot']), <String>['appBar', 'body']);
  });

  test('registry refresh after file changes uses a consistent analysis session', () async {
    final String card = '${EngineFixture.root}/lib/widgets/cliente_card.dart';
    for (int i = 0; i < 3; i++) {
      await f.engine.filesChanged(<String>[card]);
      final Map<String, Object?> palette = await f.engine.palette();
      expect((palette['widgets']! as List<Object?>).cast<Map<String, Object?>>().any((w) => w['id'] == 'project:ClienteCard'), isTrue);
    }
  });
}
