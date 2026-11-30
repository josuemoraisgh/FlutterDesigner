import 'package:test/test.dart';

import 'phase2_test.dart' show has;
import 'test_support.dart';

/// Object editors for any value class (L-003): the project's, any package's
/// or the SDK's — not only a curated list — and never for resources.
void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  const String screen = '''
import 'package:material_ui/material_ui.dart';

class Endereco {
  const Endereco({required this.rua, this.numero = 0});
  final String rua;
  final int numero;
}

class CartaoEndereco extends StatelessWidget {
  const CartaoEndereco({super.key, required this.endereco, this.extra});
  final Endereco endereco;
  final Endereco? extra;

  @override
  Widget build(BuildContext context) => Text(endereco.rua);
}

class Tela extends StatelessWidget {
  const Tela({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        CartaoEndereco(endereco: const Endereco(rua: 'Rua A')),
        ElevatedButton(onPressed: null, child: const Text('ok')),
        TextField(),
      ],
    );
  }
}
''';

  Map<String, Object?> property(Map<String, Object?> description, String name) =>
      (description['properties']! as List<Object?>).cast<Map<String, Object?>>().firstWhere((Map<String, Object?> p) => p['name'] == name);

  test('a project value class is edited property by property', () async {
    final Map<String, Object?> endereco = property(await f.describe(screen, 'CartaoEndereco(endereco'), 'endereco');
    expect(endereco['editor'], 'object');
    expect(endereco['objectType'], 'Endereco');
    final List<String> fields = <String>[for (final Object? p in endereco['properties']! as List<Object?>) (p! as Map)['name']! as String];
    expect(fields, containsAll(<String>['rua', 'numero']));
    final String out = await f.apply(screen, 'setProperty', <String, Object?>{
      'target': EngineFixture.loc(screen, 'CartaoEndereco(endereco'),
      'name': 'numero',
      'path': <String>['endereco'],
      'value': <String, Object?>{'kind': 'literal', 'value': 12},
    });
    expect(out, has("CartaoEndereco(endereco: const Endereco(rua: 'Rua A', numero: 12))"));
  });

  test('a missing value object is created with the edited field', () async {
    final String out = await f.apply(screen, 'setProperty', <String, Object?>{
      'target': EngineFixture.loc(screen, 'CartaoEndereco(endereco'),
      'name': 'rua',
      'path': <String>['extra'],
      'value': <String, Object?>{'kind': 'literal', 'value': 'Rua B'},
    });
    expect(out, has("extra: const Endereco(rua: 'Rua B')"));
  });

  test('SDK value classes beyond the curated list (ButtonStyle)', () async {
    expect(property(await f.describe(screen, 'ElevatedButton('), 'style')['editor'], 'object');
  });

  test('resources are never created inline (controllers, focus nodes)', () async {
    final Map<String, Object?> d = await f.describe(screen, 'TextField(');
    expect(property(d, 'controller')['editor'], isNot('object'));
    expect(property(d, 'focusNode')['editor'], isNot('object'));
  });
}
