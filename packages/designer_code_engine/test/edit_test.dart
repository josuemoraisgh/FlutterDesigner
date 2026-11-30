import 'package:test/test.dart';

import 'test_support.dart';

void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  const String material = "import 'package:material_ui/material_ui.dart';";
  Map<String, Object?> loc(String s, String n, {int occurrence = 0}) => EngineFixture.loc(s, n, occurrence: occurrence);

  group('setProperty', () {
    test('changes exactly one argument and keeps the rest byte-identical', () async {
      final String source = screenFile(material, '''
Container(
      // Comentário do desenvolvedor.
      width: 100,
      height: 50,
      child: Text(nomeDoBotao()),
    )''').replaceFirst('void salvar() {}', "String nomeDoBotao() => 'x';");
      final Map<String, Object?> result = await f.edit(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Container('),
        'name': 'width',
        'value': <String, Object?>{'kind': 'literal', 'value': 200},
      });
      expect(result['status'], 'ok');
      expect(result['newContent'], source.replaceFirst('width: 100', 'width: 200'));
      expect(result['edit'], <String, Object?>{'offset': source.indexOf('100'), 'length': 1, 'replacement': '2'});
      expect(result['anchor'], containsPair('line', loc(source, 'Container(')['line']));
    });

    test('adds a missing named argument before child', () async {
      final String source = screenFile(material, "const Padding(padding: EdgeInsets.all(8), child: Text('a'))");
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Text('),
        'name': 'maxLines',
        'value': <String, Object?>{'kind': 'literal', 'value': 2},
      });
      expect(out, contains("Text('a', maxLines: 2)"));
    });

    test('enum and color values; const added only outside const contexts', () async {
      final String source = screenFile(material, '''
Column(
      children: [
        Container(color: Colors.red),
        const ColoredBox(color: Colors.red),
      ],
    )''');
      final String c1 = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Container('),
        'name': 'color',
        'value': <String, Object?>{'kind': 'color', 'argb': 0xFF2196F3},
      });
      expect(c1, contains('Container(color: const Color(0xFF2196F3))'));
      final String c2 = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'ColoredBox('),
        'name': 'color',
        'value': <String, Object?>{'kind': 'color', 'argb': 0xFF2196F3},
      });
      expect(c2, contains('const ColoredBox(color: Color(0xFF2196F3))'));
      final String c3 = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Column('),
        'name': 'mainAxisAlignment',
        'value': <String, Object?>{'kind': 'enum', 'value': 'spaceBetween'},
      });
      expect(c3, contains('mainAxisAlignment: MainAxisAlignment.spaceBetween'));
    });

    test('refuses to overwrite an expression unless explicitly requested', () async {
      final String source = screenFile(material, 'SizedBox(width: MediaQuery.sizeOf(context).width / 2)');
      final Map<String, Object?> params = <String, Object?>{
        'target': loc(source, 'SizedBox('),
        'name': 'width',
        'value': <String, Object?>{'kind': 'literal', 'value': 10},
      };
      final Map<String, Object?> refused = await f.edit(source, 'setProperty', params);
      expect(refused['status'], 'refused');
      expect(refused['code'], 'expressionWouldBeOverwritten');
      final String out = await f.apply(source, 'setProperty', <String, Object?>{...params, 'overwriteExpression': true});
      expect(out, contains('SizedBox(width: 10)'));
    });

    test('repairs const contexts like a developer would', () async {
      final String source = screenFile(material, "const Padding(padding: EdgeInsets.all(8), child: Text('Hi'))")
          .replaceFirst('void salvar() {}', 'final double spacing = 4;');
      final Map<String, Object?> result = await f.edit(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Padding('),
        'name': 'padding',
        'value': <String, Object?>{'kind': 'expression', 'source': 'EdgeInsets.all(spacing)'},
      });
      expect(result['status'], 'ok', reason: '$result');
      expect(result['constRepaired'], isTrue);
      expect(result['newContent'], contains("Padding(padding: EdgeInsets.all(spacing), child: const Text('Hi'))"));
      expect(result['newContent'], isNot(contains('const Padding')));
    });

    test('rejects edits that would not compile (transaction rollback)', () async {
      final String source = screenFile(material, 'const SizedBox(width: 10)');
      final Map<String, Object?> result = await f.edit(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'SizedBox('),
        'name': 'width',
        'value': <String, Object?>{'kind': 'expression', 'source': "'not a number'"},
      });
      expect(result['status'], 'rejected');
      expect(result['diagnostics'], isNotEmpty);
      expect(result.containsKey('newContent'), isFalse);
    });

    test('does not reformat files that were not dart-format clean', () async {
      final String source = screenFile(material, 'Container(width:   100,height:50)');
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Container('),
        'name': 'height',
        'value': <String, Object?>{'kind': 'literal', 'value': 60},
      });
      expect(out, contains('Container(width:   100,height:60)'));
    });

    test('removeProperty resets to default; required ones are refused', () async {
      final String source = screenFile(material, "Text('a', maxLines: 2, softWrap: true)");
      final String out = await f.apply(source, 'removeProperty', <String, Object?>{
        'target': loc(source, 'Text('),
        'name': 'maxLines',
      });
      expect(out, contains("Text('a', softWrap: true)"));
      final Map<String, Object?> refused = await f.edit(
        screenFile(material, "const Padding(padding: EdgeInsets.zero, child: Text('a'))"),
        'removeProperty',
        <String, Object?>{
          'target': loc(screenFile(material, "const Padding(padding: EdgeInsets.zero, child: Text('a'))"), 'Padding('),
          'name': 'padding',
        },
      );
      expect(refused['code'], 'requiredProperty');
    });
  });

  group('structure', () {
    final String column = screenFile(material, '''
Column(
      children: [
        const Text('A'),
        const Text('B'),
        ElevatedButton(onPressed: salvar, child: const Text('Salvar')),
      ],
    )''');

    test('inserts between siblings identified by runtime locations', () async {
      final Map<String, Object?> result = await f.edit(column, 'insertWidget', <String, Object?>{
        'parent': loc(column, 'Column('),
        'after': loc(column, "Text('A')"),
        'before': loc(column, "Text('B')"),
        'widget': <String, Object?>{'definitionId': 'sdk:TextField'},
      });
      expect(result['status'], 'ok', reason: '$result');
      final String out = result['newContent']! as String;
      expect(
        out,
        contains("const Text('A'),\n        const TextField(decoration: InputDecoration(labelText: 'Label')),\n        const Text('B'),"),
      );
      final Map<String, Object?> anchor = result['anchor']! as Map<String, Object?>;
      expect(anchor, containsPair('line', loc(out, 'TextField(')['line']));
      expect(anchor, containsPair('column', loc(out, 'TextField(')['column']));
    });

    test('inserts into an empty single slot and asks when occupied', () async {
      final String source = screenFile(material, 'Container(width: 10)');
      final String out = await f.apply(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Container('),
        'widget': <String, Object?>{'definitionId': 'sdk:Text'},
      });
      expect(out, contains("Container(width: 10, child: const Text('Text'))"));

      final Map<String, Object?> decision = await f.edit(out, 'insertWidget', <String, Object?>{
        'parent': loc(out, 'Container('),
        'widget': <String, Object?>{'definitionId': 'sdk:Icon'},
      });
      expect(decision['status'], 'needsDecision');
      final String wrapped = await f.apply(out, 'insertWidget', <String, Object?>{
        'parent': loc(out, 'Container('),
        'widget': <String, Object?>{'definitionId': 'sdk:Icon'},
        'strategy': 'wrapColumn',
      });
      expect(wrapped, contains("child: Column(children: [const Text('Text'), const Icon(Icons.star)])"));
    });

    test('adds the right import when inserting a widget from another library', () async {
      final String source = screenFile("import 'package:flutter/widgets.dart';", "Column(children: const [Text('x')])");
      final String out = await f.apply(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Column('),
        'widget': <String, Object?>{'definitionId': 'sdk:ElevatedButton'},
      });
      expect(out, contains("import 'package:material_ui/material_ui.dart';"), reason: 'project depends on material_ui');
      expect(out, contains('ElevatedButton(onPressed: () {}'));
    });

    test('project widgets with required inputs need explicit values', () async {
      final String source = screenFile(material, 'Column(children: [])');
      final Map<String, Object?> palette = await f.engine.palette();
      final List<Map<String, Object?>> widgets = (palette['widgets']! as List<Object?>).cast<Map<String, Object?>>();
      final Map<String, Object?> card = widgets.firstWhere((Map<String, Object?> w) => w['id'] == 'project:ClienteCard');
      expect(card['requiredInputs'], isEmpty, reason: 'String params get design-time defaults');
      final Map<String, Object?> pedido = widgets.firstWhere((Map<String, Object?> w) => w['id'] == 'project:PedidoTile');
      expect((pedido['requiredInputs']! as List<Object?>).single, containsPair('name', 'pedido'));
      expect(widgets.any((Map<String, Object?> w) => w['className'] == '_PrivateWidget'), isFalse);

      final String withCard = await f.apply(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Column('),
        'widget': <String, Object?>{'definitionId': 'project:ClienteCard'},
      });
      expect(withCard, contains("import 'package:sample_app/widgets/cliente_card.dart';"));
      expect(withCard, contains("const ClienteCard(nome: 'Nome', foto: 'Foto')"));

      final Map<String, Object?> refused = await f.edit(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Column('),
        'widget': <String, Object?>{'definitionId': 'project:PedidoTile'},
      });
      expect(refused['code'], 'requiresInput');
      final String withPedido = await f.apply(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Column('),
        'widget': <String, Object?>{'definitionId': 'project:PedidoTile'},
        'arguments': <String, Object?>{'pedido': "const Pedido('P-1')"},
      });
      expect(withPedido, contains("PedidoTile(pedido: const Pedido('P-1'))"));
    });

    test('deletes list entries; refuses required slots and roots', () async {
      final String out = await f.apply(column, 'deleteWidget', <String, Object?>{'target': loc(column, "Text('B')")});
      expect(out, isNot(contains("Text('B')")));
      expect(out, contains("const Text('A'),\n        ElevatedButton("));

      final String expanded = screenFile(material, "Row(children: [Expanded(child: Text('x'))])");
      final Map<String, Object?> required = await f.edit(expanded, 'deleteWidget', <String, Object?>{
        'target': loc(expanded, "Text('x')"),
      });
      expect(required['code'], 'requiredSlot');
      final Map<String, Object?> root = await f.edit(column, 'deleteWidget', <String, Object?>{'target': loc(column, 'Column(')});
      expect(root['code'], 'cannotDeleteRoot');
    });

    test('moves and reorders keeping the original source text', () async {
      final String moved = await f.apply(column, 'moveWidget', <String, Object?>{
        'target': loc(column, 'ElevatedButton('),
        'parent': loc(column, 'Column('),
        'before': loc(column, "Text('A')"),
      });
      expect(moved.indexOf('ElevatedButton(onPressed: salvar'), lessThan(moved.indexOf("Text('A')")));
      final String down = await f.apply(column, 'moveSibling', <String, Object?>{
        'target': loc(column, "Text('A')"),
        'direction': 'down',
      });
      expect(down.indexOf("Text('B')"), lessThan(down.indexOf("Text('A')")));
    });

    test('wrap and unwrap', () async {
      final Map<String, Object?> wrapped = await f.edit(column, 'wrapWidget', <String, Object?>{
        'target': loc(column, 'ElevatedButton('),
        'wrapper': 'sdk:Padding',
      });
      expect(wrapped['status'], 'ok', reason: '$wrapped');
      final String out = wrapped['newContent']! as String;
      expect(out, contains('Padding(\n          padding: const EdgeInsets.all(8),\n          child: ElevatedButton('));
      expect(wrapped['anchor'], allOf(containsPair('line', loc(out, 'Padding(')['line']), containsPair('column', loc(out, 'Padding(')['column'])));

      final String unwrapped = await f.apply(out, 'unwrapWidget', <String, Object?>{'target': loc(out, 'Padding(')});
      expect(unwrapped, column);
    });

    test('duplicate copies the entry after itself', () async {
      final String out = await f.apply(column, 'duplicateWidget', <String, Object?>{'target': loc(column, "Text('B')")});
      expect(RegExp("Text\\('B'\\)").allMatches(out).length, 2);
    });

    test('collection for/if entries are preserved and treated as units', () async {
      final String source = screenFile(material, '''
Column(
      children: [
        const Text('Header'),
        for (final item in const ['a', 'b']) Text(item),
        const Text('Footer'),
      ],
    )''');
      final Map<String, Object?> refused = await f.edit(source, 'deleteWidget', <String, Object?>{
        'target': loc(source, 'Text(item)'),
      });
      expect(refused['code'], 'insideControlFlow');
      final String out = await f.apply(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Column('),
        'after': loc(source, 'Text(item)'),
        'widget': <String, Object?>{'definitionId': 'sdk:Divider'},
      });
      expect(out, contains("for (final item in const ['a', 'b']) Text(item),\n        const Divider(),\n        const Text('Footer'),"));
    });
  });

  test('every SDK catalog template inserts without analysis errors', () async {
    final String source = screenFile(material, 'Column(children: [])');
    final List<Map<String, Object?>> widgets = ((await f.engine.palette())['widgets']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .where((Map<String, Object?> w) => w['source'] == 'sdk')
        .toList();
    expect(widgets.length, greaterThan(40));
    final List<String> failures = <String>[];
    for (final Map<String, Object?> w in widgets) {
      final Map<String, Object?> result = await f.edit(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Column('),
        'widget': <String, Object?>{'definitionId': w['id']},
      });
      if (result['status'] != 'ok') failures.add('${w['id']}: $result');
      if (result['constRepaired'] == true) failures.add('${w['id']}: constCapable flag is wrong (needed const repair)');
    }
    expect(failures, isEmpty);
  });

  test('every wrapper template wraps without analysis errors', () async {
    final String source = screenFile(material, "Column(children: [const Text('x')])");
    final List<String> failures = <String>[];
    for (final Map<String, Object?> w in await f.engine.wrappers()) {
      final Map<String, Object?> result = await f.edit(source, 'wrapWidget', <String, Object?>{
        'target': loc(source, "Text('x')"),
        'wrapper': w['id'],
      });
      if (result['status'] != 'ok') failures.add('${w['id']}: $result');
    }
    expect(failures, isEmpty);
  });
}
