import 'dart:io';

import 'package:test/test.dart';

import 'test_support.dart';

/// Ignores line breaks/indentation/trailing commas introduced by dart format.
String flat(String s) => s
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAllMapped(RegExp(r',\s*([)\]}])'), (Match m) => m.group(1)!)
    .replaceAll('( ', '(')
    .replaceAll('[ ', '[')
    .replaceAll(' )', ')')
    .replaceAll(' ]', ']')
    .replaceAll(' ?.', '?.');

Matcher has(String expected) => predicate((Object? out) => flat('$out').contains(flat(expected)), 'contains (modulo formatting) $expected');

void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  const String material = "import 'package:material_ui/material_ui.dart';";
  Map<String, Object?> loc(String s, String n, {int occurrence = 0}) => EngineFixture.loc(s, n, occurrence: occurrence);
  Map<String, Object?> prop(Map<String, Object?> d, String name) =>
      (d['properties']! as List<Object?>).cast<Map<String, Object?>>().firstWhere((Map<String, Object?> p) => p['name'] == name);

  group('composite (nested) properties', () {
    test('absent TextStyle is described as an object with typed children', () async {
      final String source = screenFile(material, "const Text('a')");
      final Map<String, Object?> style = prop(await f.describe(source, 'Text('), 'style');
      expect(style['editor'], 'object');
      expect(style['objectType'], 'TextStyle');
      final Map<String, Object?> fontWeight = prop(style, 'fontWeight');
      expect(fontWeight['editor'], 'preset');
      expect((fontWeight['hints']! as Map<String, Object?>)['values'], contains('bold'));
      expect(prop(style, 'fontSize')['editor'], 'double');
      expect(prop(style, 'color')['editor'], 'color');
    });

    test('creates the composite when missing, const where possible', () async {
      final String source = screenFile(material, "Text('a')");
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Text('),
        'path': <String>['style'],
        'name': 'fontSize',
        'value': <String, Object?>{'kind': 'literal', 'value': 18},
      });
      expect(out, has("Text('a', style: const TextStyle(fontSize: 18))"));
    });

    test('edits inside an existing composite without touching siblings', () async {
      final String source = screenFile(material, "const Text('a', style: TextStyle(fontSize: 12, height: 1.2))");
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Text('),
        'path': <String>['style'],
        'name': 'fontWeight',
        'value': <String, Object?>{'kind': 'preset', 'value': 'bold'},
      });
      expect(out, has('TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.bold)'));
      final Map<String, Object?> style = prop(await f.describe(out, 'Text('), 'style');
      expect((prop(style, 'fontWeight')['value']! as Map<String, Object?>)['value'], 'bold');
      expect((prop(style, 'fontSize')['value']! as Map<String, Object?>)['value'], 12);
    });

    test('theme expressions are edited idiomatically with copyWith', () async {
      final String source = screenFile(material, "Text('a', style: Theme.of(context).textTheme.bodyLarge)");
      final Map<String, Object?> style = prop(await f.describe(source, 'Text('), 'style');
      expect(style['viaCopyWith'], isTrue);
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Text('),
        'path': <String>['style'],
        'name': 'fontSize',
        'value': <String, Object?>{'kind': 'literal', 'value': 20},
      });
      expect(out, has('style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontSize: 20)'));
      final String out2 = await f.apply(out, 'setProperty', <String, Object?>{
        'target': loc(out, 'Text('),
        'path': <String>['style'],
        'name': 'color',
        'value': <String, Object?>{'kind': 'color', 'argb': 0xFFFF0000},
      });
      expect(out2, has('bodyLarge?.copyWith(fontSize: 20, color: const Color(0xFFFF0000))'));
      final Map<String, Object?> again = prop(await f.describe(out2, 'Text('), 'style');
      expect((prop(again, 'fontSize')['value']! as Map<String, Object?>)['value'], 20);
    });

    test('decoration border radius through BoxDecoration (const-safe idiom)', () async {
      final String source = screenFile(material, 'Container(width: 10)');
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'Container('),
        'path': <String>['decoration'],
        'name': 'borderRadius',
        'value': <String, Object?>{'kind': 'borderRadius', 'topLeft': 12, 'topRight': 12, 'bottomLeft': 12, 'bottomRight': 12},
      });
      expect(out, has('decoration: const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(12)))'));
      final Map<String, Object?> radius = prop(prop(await f.describe(out, 'Container('), 'decoration'), 'borderRadius');
      expect(radius['editor'], 'borderRadius');
      expect((radius['value']! as Map<String, Object?>)['topLeft'], 12);
    });

    test('BorderRadius outside const context uses BorderRadius.circular; only() per corner', () async {
      final String source = screenFile(material, 'ClipRRect(borderRadius: BorderRadius.zero, child: Text(DateTime.now().toString()))');
      final String all = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'ClipRRect('),
        'name': 'borderRadius',
        'value': <String, Object?>{'kind': 'borderRadius', 'topLeft': 8, 'topRight': 8, 'bottomLeft': 8, 'bottomRight': 8},
      });
      expect(all, contains('borderRadius: BorderRadius.circular(8)'));
      final String only = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'ClipRRect('),
        'name': 'borderRadius',
        'value': <String, Object?>{'kind': 'borderRadius', 'topLeft': 8, 'topRight': 8, 'bottomLeft': 0, 'bottomRight': 0},
      });
      expect(only, has('BorderRadius.only(topLeft: Radius.circular(8), topRight: Radius.circular(8))'));
    });

    test('BoxConstraints editor values', () async {
      final String source = screenFile(material, 'ConstrainedBox(constraints: const BoxConstraints(minWidth: 10), child: const SizedBox())');
      final Map<String, Object?> constraints = prop(await f.describe(source, 'ConstrainedBox('), 'constraints');
      expect(constraints['editor'], 'boxConstraints');
      expect((constraints['value']! as Map<String, Object?>)['minWidth'], 10);
      final String out = await f.apply(source, 'setProperty', <String, Object?>{
        'target': loc(source, 'ConstrainedBox('),
        'name': 'constraints',
        'value': <String, Object?>{'kind': 'boxConstraints', 'minWidth': 0, 'maxWidth': 400},
      });
      expect(out, has('constraints: const BoxConstraints(maxWidth: 400)'));
    });
  });

  group('Stack positioning', () {
    test('drop into a Stack wraps with Positioned at the drop point', () async {
      final String source = screenFile(material, 'Stack(children: [])');
      final String out = await f.apply(source, 'insertWidget', <String, Object?>{
        'parent': loc(source, 'Stack('),
        'widget': <String, Object?>{'definitionId': 'sdk:Text'},
        'positioned': <String, Object?>{'left': 30.4, 'top': 40},
      });
      expect(out, has("Stack(children: [Positioned(left: 30, top: 40, child: const Text('Text'))])"));
    });

    test('setProperties moves a Positioned in one transaction (merged insertions)', () async {
      final String source = screenFile(material, "Stack(children: [Positioned(child: Text('x'))])");
      final Map<String, Object?> result = await f.edit(source, 'setProperties', <String, Object?>{
        'target': loc(source, 'Positioned('),
        'values': <Object?>[
          <String, Object?>{'name': 'left', 'value': <String, Object?>{'kind': 'literal', 'value': 10}},
          <String, Object?>{'name': 'top', 'value': <String, Object?>{'kind': 'literal', 'value': 20}},
        ],
      });
      expect(result['status'], 'ok', reason: '$result');
      expect(result['newContent'], has("Positioned(left: 10, top: 20, child: Text('x'))"));
    });

    test('wrap with an explicit template', () async {
      final String source = screenFile(material, "Stack(children: [const Text('x')])");
      final String out = await f.apply(source, 'wrapWidget', <String, Object?>{
        'target': loc(source, "Text('x')"),
        'template': r'@{Positioned}(left: 5, top: 6, child: $child)',
      });
      expect(out, has("Positioned(left: 5, top: 6, child: const Text('x'))"));
    });
  });

  group('events', () {
    test('creates a typed handler method named after the button label', () async {
      final String source = screenFile(material, "const ElevatedButton(onPressed: null, child: Text('Salvar'))");
      final Map<String, Object?> result = await f.edit(source, 'createEventHandler', <String, Object?>{
        'target': loc(source, 'ElevatedButton('),
        'name': 'onPressed',
      });
      expect(result['status'], 'ok', reason: '$result');
      final String out = result['newContent']! as String;
      expect(out, has("ElevatedButton(onPressed: _onSalvarPressed, child: const Text('Salvar'))"));
      expect(out, contains('void _onSalvarPressed() {'));
      expect(out, contains('// TODO: handle onPressed.'));

      final Map<String, Object?> d = await f.describe(out, 'ElevatedButton(');
      final Map<String, Object?> value = (d['events']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .firstWhere((Map<String, Object?> e) => e['name'] == 'onPressed')['value']! as Map<String, Object?>;
      expect(value['kind'], 'methodRef');
      final Map<String, Object?> declaration = value['declaration']! as Map<String, Object?>;
      expect(declaration['line'], out.split('\n').indexWhere((String l) => l.contains('void _onSalvarPressed')) + 1);
    });

    test('extracts an existing closure into a method preserving its body', () async {
      final String source = screenFile(material, '''
TextField(
      onChanged: (texto) {
        debugPrint(texto);
      },
    )''');
      final String out = await f.apply(source, 'createEventHandler', <String, Object?>{
        'target': loc(source, 'TextField('),
        'name': 'onChanged',
      });
      expect(out, has('TextField(onChanged: _onTextFieldChanged)'));
      expect(out, contains('void _onTextFieldChanged(String texto) {\n    debugPrint(texto);\n  }'));
    });
  });

  test('palette previews file is generated and compiles (bad entries dropped)', () async {
    final Map<String, Object?> result = await f.engine.generatePreviews();
    expect(result['count'], greaterThan(50));
    expect(result['ids'], containsAll(<String>['sdk:Text', 'sdk:ElevatedButton', 'project:ClienteCard']));
    expect(result['ids'], contains('project:PedidoTile'), reason: 'required input covered by designTimeData');
    final String content = File(result['path']! as String).readAsStringSync();
    expect(content, contains("'sdk:Expanded': () => p"));
    expect(content, contains('designerPreviewHost'));
    expect(result['validated'], isTrue);
    expect(File('${EngineFixture.root}/lib/__flutter_designer_previews__.dart').existsSync(), isFalse);
  });

  test('copy/paste carries the imports the widget needs to another file', () async {
    final String source = screenFile(
      "import 'package:material_ui/material_ui.dart';\nimport 'package:sample_app/widgets/cliente_card.dart' as cards;",
      "Column(children: [cards.ClienteCard(nome: 'Ana', foto: 'a.png'), Icon(Icons.add, color: Colors.red)])",
    );
    final Map<String, Object?> copied = await f.engine.copyWidget(
      EngineFixture.screen,
      content: source,
      target: loc(source, 'Column('),
    );
    final List<Object?> imports = copied['imports']! as List<Object?>;
    expect(imports, contains(equals(<String, Object?>{'uri': 'package:material_ui/material_ui.dart'})));
    expect(imports, contains(equals(<String, Object?>{'uri': 'package:sample_app/widgets/cliente_card.dart', 'prefix': 'cards'})));

    final String target = screenFile("import 'package:flutter/widgets.dart';", 'Row(children: [])');
    final Map<String, Object?> pasted = await f.edit(target, 'insertWidget', <String, Object?>{
      'parent': loc(target, 'Row('),
      'widget': <String, Object?>{'source': copied['source']},
      'imports': imports,
    });
    expect(pasted['status'], 'ok', reason: '$pasted');
    final String out = pasted['newContent']! as String;
    expect(out, contains("import 'package:material_ui/material_ui.dart';"));
    expect(out, contains("import 'package:sample_app/widgets/cliente_card.dart' as cards;"));
    expect(out, has("cards.ClienteCard(nome: 'Ana', foto: 'a.png')"));
  });

  test('icon browser data comes from constant evaluation', () async {
    final List<Map<String, Object?>> icons = await f.engine.icons('Icons');
    expect(icons.length, greaterThan(1000));
    final Map<String, Object?> settings = icons.firstWhere((Map<String, Object?> i) => i['name'] == 'settings');
    expect(settings['codePoint'], isA<int>());
    expect(settings['fontFamily'], 'MaterialIcons');
  });

  test('Image.asset names use the asset editor', () async {
    final String source = screenFile(material, "Image.asset('assets/logo.png')");
    final Map<String, Object?> name = (await f.describe(source, 'Image.asset('))['properties'] is List
        ? prop(await f.describe(source, 'Image.asset('), 'name')
        : <String, Object?>{};
    expect(name['editor'], 'asset');
  });
}
