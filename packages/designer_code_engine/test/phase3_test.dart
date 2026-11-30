import 'dart:io';

import 'package:test/test.dart';

import 'phase2_test.dart' show has;
import 'test_support.dart';

void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  const String material = "import 'package:material_ui/material_ui.dart';";
  Map<String, Object?> loc(String s, String n, {int occurrence = 0}) => EngineFixture.loc(s, n, occurrence: occurrence);

  test('setPropertyMany edits several widgets in one transaction', () async {
    final String source = screenFile(material, "Column(children: [Text('a'), Text('b'), Text('c')])");
    final Map<String, Object?> result = await f.edit(source, 'setPropertyMany', <String, Object?>{
      'targets': <Object?>[loc(source, "Text('a')"), loc(source, "Text('c')")],
      'name': 'maxLines',
      'value': <String, Object?>{'kind': 'literal', 'value': 2},
    });
    expect(result['status'], 'ok', reason: '$result');
    expect(result['label'], 'Set maxLines on 2 widgets');
    final String out = result['newContent']! as String;
    expect(out, has("Text('a', maxLines: 2), Text('b'), Text('c', maxLines: 2)"));
  });

  group('event actions generate plain Flutter code', () {
    final String button = screenFile(material, "ElevatedButton(onPressed: null, child: const Text('Abrir'))");

    test('navigate to a project screen (import added)', () async {
      final String out = await f.apply(button, 'setEventAction', <String, Object?>{
        'target': loc(button, 'ElevatedButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'navigate', 'widget': 'project:ClienteCard'},
      });
      expect(out, contains("import 'package:sample_app/widgets/cliente_card.dart';"));
      expect(
        out,
        has("onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (context) => const ClienteCard(nome: 'Nome', foto: 'Foto')))"),
      );
    });

    test('snackbar, dialog and pop compile', () async {
      for (final Map<String, Object?> action in <Map<String, Object?>>[
        <String, Object?>{'kind': 'snackbar', 'message': 'Salvo!'},
        <String, Object?>{'kind': 'dialog', 'title': 'Confirmar', 'message': 'Deseja salvar?'},
        <String, Object?>{'kind': 'pop'},
      ]) {
        final Map<String, Object?> result = await f.edit(button, 'setEventAction', <String, Object?>{
          'target': loc(button, 'ElevatedButton('),
          'name': 'onPressed',
          'action': action,
        });
        expect(result['status'], 'ok', reason: '$action -> $result');
      }
    });

    test('existing code needs confirmation; callback arity follows the event type', () async {
      final String field = screenFile(material, "TextField(onChanged: (value) { debugPrint(value); })");
      final Map<String, Object?> decision = await f.edit(field, 'setEventAction', <String, Object?>{
        'target': loc(field, 'TextField('),
        'name': 'onChanged',
        'action': <String, Object?>{'kind': 'pop'},
      });
      expect(decision['status'], 'needsDecision');
      final String out = await f.apply(field, 'setEventAction', <String, Object?>{
        'target': loc(field, 'TextField('),
        'name': 'onChanged',
        'action': <String, Object?>{'kind': 'pop'},
        'strategy': 'replace',
      });
      expect(out, has('TextField(onChanged: (_) => Navigator.of(context).pop())'));
    });
  });

  test('@Preview functions become palette entries with real previews', () async {
    final List<Map<String, Object?>> widgets = ((await f.engine.palette())['widgets']! as List<Object?>).cast<Map<String, Object?>>();
    final Map<String, Object?> preview = widgets.firstWhere((Map<String, Object?> w) => w['group'] == 'Previews');
    expect(preview['id'], 'preview:previews.dart:clienteCardPreview');
    expect(preview['displayName'], 'Cliente card');
    expect(preview['category'], 'Clientes');
    expect(widgets.any((Map<String, Object?> w) => w['className'] == 'helper'), isFalse);
    final Map<String, Object?> generated = await f.engine.generatePreviews();
    expect(generated['ids'], contains('preview:previews.dart:clienteCardPreview'));
    expect(generated['dropped'], isEmpty, reason: '${generated['dropped']} ${generated['problems']}');
    expect(File(generated['path']! as String).readAsStringSync(), contains('designerThemeSnapshot'));
  });
}
