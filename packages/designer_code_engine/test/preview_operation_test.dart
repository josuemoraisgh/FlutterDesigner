import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'phase2_test.dart' show has;
import 'test_support.dart';

/// `addPreview` (official tools, phase 4): an official `@Preview` function
/// for a component, one annotation per variation, with the same design-time
/// values as a Component Session. The official Widget Preview renders them.
void main() {
  late DesignerCodeEngine engine;
  final String cards = p.join(EngineFixture.root, 'lib', 'widgets', 'cliente_card.dart');
  final String samples = p.join(EngineFixture.root, 'lib', 'widgets', 'component_samples.dart');

  setUpAll(() => engine = DesignerCodeEngine.open(projectRoot: EngineFixture.root));
  tearDownAll(() => engine.dispose());

  Future<Map<String, Object?>> addPreview(String file, Map<String, Object?> params, {String? content}) =>
      engine.edit(file, content: content ?? File(file).readAsStringSync(), operation: 'addPreview', params: params);

  test('light/dark/large-text variations of a component, with generated values', () async {
    final Map<String, Object?> r = await addPreview(cards, <String, Object?>{
      'className': 'ClienteCard',
      'variations': <String>['light', 'dark', 'largeText'],
    });
    expect(r['status'], 'ok', reason: '$r');
    final String out = r['newContent']! as String;
    expect(out, contains("import 'package:flutter/widget_previews.dart';"));
    expect(out, has("@Preview(group: 'ClienteCard', name: 'ClienteCard · light', brightness: Brightness.light)"));
    expect(out, has("@Preview(group: 'ClienteCard', name: 'ClienteCard · dark', brightness: Brightness.dark)"));
    expect(out, has("@Preview(group: 'ClienteCard', name: 'ClienteCard · text 2×', textScaleFactor: 2.0)"));
    expect(out, has("Widget clienteCardPreview() => ClienteCard(nome: 'Nome', foto: 'Foto');"));
    expect(r['label'], 'Add @Preview for ClienteCard (light, dark, text 2×)');

    // A second preview gets a free name; sizes use Size.
    final Map<String, Object?> again = await addPreview(cards, <String, Object?>{'className': 'ClienteCard', 'variations': <String>['phone', 'tablet']}, content: out);
    expect(again['status'], 'ok', reason: '$again');
    expect(again['newContent'], has("@Preview(group: 'ClienteCard', name: 'ClienteCard · phone', size: Size(390, 844))"));
    expect(again['newContent'], has('Widget clienteCardPreview2() =>'));
  });

  test('design-time data and project factories are used; nothing is invented', () async {
    final Map<String, Object?> pedido = await addPreview(cards, <String, Object?>{'className': 'PedidoTile'});
    expect(pedido['status'], 'ok', reason: '$pedido');
    expect(pedido['newContent'], has("Widget pedidoTilePreview() => PedidoTile(pedido: const Pedido('P-001'));"));

    final Map<String, Object?> resumo = await addPreview(samples, <String, Object?>{'className': 'ClienteResumo'});
    expect(resumo['newContent'], has('Widget clienteResumoPreview() => ClienteResumo(cliente: previewCliente());'));

    final Map<String, Object?> missing = await addPreview(samples, <String, Object?>{'className': 'FonteBadge'});
    expect(missing['status'], 'refused');
    expect(missing['code'], 'missingArguments');
    expect(missing['message'], contains('fonte: Fonte'));
    final Map<String, Object?> given = await addPreview(samples, <String, Object?>{
      'className': 'FonteBadge',
      'arguments': <String, Object?>{'fonte': 'const FonteLocal()'},
    });
    expect(given['newContent'], has('Widget fonteBadgePreview() => FonteBadge(fonte: const FonteLocal());'));
  });

  test('invalid requests are refused', () async {
    Future<String?> code(String file, Map<String, Object?> params) async => (await addPreview(file, params))['code'] as String?;
    expect(await code(samples, <String, Object?>{'className': 'Produto'}), 'notAComponent');
    expect(await code(cards, <String, Object?>{'className': 'ClienteCard', 'variations': <String>['sepia']}), 'invalidParams');
    expect(await code(cards, <String, Object?>{'className': 'ClienteCard', 'functionName': 'ClienteCard'}), 'nameTaken');
  });
}
