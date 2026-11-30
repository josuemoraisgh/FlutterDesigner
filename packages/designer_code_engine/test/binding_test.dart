import 'package:test/test.dart';

import 'phase2_test.dart' show has;
import 'test_support.dart';

/// Data binding (§20) and state-management actions (§31/§32): values in
/// scope, setState, ValueNotifier, provider, flutter_bloc and Riverpod,
/// discovered by the analyzer — no annotations in the app.
void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  Map<String, Object?> loc(String s, String n, {int occurrence = 0}) => EngineFixture.loc(s, n, occurrence: occurrence);

  const String stateful = '''
import 'package:material_ui/material_ui.dart';

import '../widgets/cliente_card.dart';

class Perfil {
  const Perfil(this.nome, this.idade);
  final String nome;
  final int idade;
}

class ContadorScreen extends StatefulWidget {
  const ContadorScreen({super.key, required this.titulo});

  final String titulo;

  @override
  State<ContadorScreen> createState() => _ContadorScreenState();
}

class _ContadorScreenState extends State<ContadorScreen> {
  int _count = 0;
  bool _ativo = false;
  String? _apelido;
  final Perfil perfil = const Perfil('Ana', 30);
  final ValueNotifier<int> cliques = ValueNotifier<int>(0);

  @override
  Widget build(BuildContext context) {
    final List<Pedido> pedidos = const <Pedido>[];
    return Column(
      children: [
        Text('Olá'),
        ElevatedButton(onPressed: null, child: const Text('Somar')),
        SizedBox(width: 10),
        for (final Pedido p in pedidos) Text('x'),
      ],
    );
  }
}
''';

  const String consumer = '''
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class PainelScreen extends ConsumerWidget {
  const PainelScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(children: [Text('valor'), TextButton(onPressed: null, child: Text('mais'))]);
  }
}
''';

  Future<List<Map<String, Object?>>> candidates(String source, String needle, String name, {List<String> path = const <String>[], int occurrence = 0}) async {
    final Map<String, Object?> result = await f.engine.bindings(
      EngineFixture.screen,
      content: source,
      target: loc(source, needle, occurrence: occurrence),
      name: name,
      path: path,
    );
    return <Map<String, Object?>>[for (final Object? c in result['candidates']! as List<Object?>) (c! as Map).cast<String, Object?>()];
  }

  List<String> expressions(List<Map<String, Object?>> list) => <String>[for (final Map<String, Object?> c in list) c['expression']! as String];

  Map<String, Object?> byExpression(List<Map<String, Object?>> list, String expression) =>
      list.firstWhere((Map<String, Object?> c) => c['expression'] == expression, orElse: () => throw StateError('$expression not in ${expressions(list)}'));

  group('bindings', () {
    test('values in scope matching a String parameter, adapted idiomatically', () async {
      final List<Map<String, Object?>> list = await candidates(stateful, "Text('Olá')", 'data');
      final List<String> all = expressions(list);
      expect(all, containsAll(<String>['widget.titulo', 'perfil.nome', "_apelido ?? ''", r"'$_count'", r"'${perfil.idade}'", r"'${pedidos.length}'"]));
      expect(byExpression(list, 'widget.titulo')['group'], 'Widget');
      expect(byExpression(list, 'perfil.nome')['group'], 'State');
      expect(byExpression(list, r"'$_count'")['conversion'], 'toString');
      expect(byExpression(list, "_apelido ?? ''")['conversion'], 'default');
      expect(all.where((String e) => e.contains('context')).where((String e) => !e.contains('watch')), isEmpty, reason: 'BuildContext is a handle, not a value');
      // ValueNotifier: bound through ValueListenableBuilder.
      final Map<String, Object?> notifier = byExpression(list, r"'$value'");
      expect(notifier['label'], 'cliques.value');
      expect(notifier['wrapsWith'], 'ValueListenableBuilder(cliques)');
    });

    test('provider, bloc and cubit values are discovered without annotations', () async {
      final List<String> all = expressions(await candidates(stateful, "Text('Olá')", 'data'));
      expect(all, contains('context.watch<CartModel>().summary'));
      expect(all, contains(r"'${context.watch<CartModel>().total}'"));
      expect(all, contains(r"'${context.watch<CounterCubit>().state}'"));
      expect(all, contains(r"'${context.watch<TodoBloc>().state.count}'"));
      expect(all.where((String e) => e.contains('ref.')), isEmpty, reason: 'no WidgetRef in a plain State');
    });

    test('loop variables and nested property types', () async {
      final List<String> inLoop = expressions(await candidates(stateful, "Text('x')", 'data'));
      expect(inLoop, contains('p.codigo'));
      final List<String> width = expressions(await candidates(stateful, 'SizedBox(width', 'width'));
      expect(width, contains('_count.toDouble()'));
      expect(width, isNot(contains('widget.titulo')));
      final List<Map<String, Object?>> color = await candidates(stateful, "Text('Olá')", 'fontSize', path: <String>['style']);
      expect(expressions(color), contains('_count.toDouble()'));
    });

    test('bindProperty writes the expression; const contexts are repaired', () async {
      final String bound = await f.apply(stateful, 'bindProperty', <String, Object?>{
        'target': loc(stateful, "Text('Olá')"),
        'name': 'data',
        'candidate': 'widget.titulo',
      });
      expect(bound, has('Text(widget.titulo)'));
      final String counted = await f.apply(stateful, 'bindProperty', <String, Object?>{
        'target': loc(stateful, "Text('Somar')"),
        'name': 'data',
        'candidate': r"'$_count'",
      });
      expect(counted, has(r"child: Text('$_count')"));
      expect(counted, isNot(contains(r"const Text('$_count')")));
    });

    test('bindProperty with a ValueNotifier wraps the widget in ValueListenableBuilder', () async {
      final Map<String, Object?> result = await f.edit(stateful, 'bindProperty', <String, Object?>{
        'target': loc(stateful, "Text('Olá')"),
        'name': 'data',
        'candidate': r"cliques=>'$value'",
      });
      expect(result['status'], 'ok', reason: '$result');
      final String out = result['newContent']! as String;
      expect(out, has(r"ValueListenableBuilder(valueListenable: cliques, builder: (context, value, _) => Text('$value'))"));
      final Map<String, Object?> anchor = result['anchor']! as Map<String, Object?>;
      expect(out.substring(anchor['offset']! as int).startsWith('Text('), isTrue, reason: 'the bound widget stays selected');
    });

    test('bindProperty with provider adds the provider and model imports', () async {
      final String out = await f.apply(stateful, 'bindProperty', <String, Object?>{
        'target': loc(stateful, "Text('Olá')"),
        'name': 'data',
        'candidate': '@use{WatchContext|package:provider/provider.dart}context.watch<@{CartModel|package:sample_app/state/cart_model.dart}>().summary',
      });
      expect(out, has('Text(context.watch<CartModel>().summary)'));
      expect(out, contains("import 'package:provider/provider.dart';"));
      expect(out, contains("state/cart_model.dart';"));
    });

    test('describeWidget flags values that read state as bindings (not constants)', () async {
      Future<Map<String, Object?>> dataOf(String source, String needle) async {
        final Map<String, Object?> d = await f.describe(source, needle);
        final List<Object?> properties = d['properties']! as List<Object?>;
        final Map<String, Object?> data = properties.cast<Map<String, Object?>>().firstWhere((Map<String, Object?> p) => p['name'] == 'data');
        return data['value']! as Map<String, Object?>;
      }

      final String bound = stateful
          .replaceFirst("Text('Olá')", r"Text('${perfil.idade} anos')")
          .replaceFirst("Text('x')", 'Text(_ContadorScreenState.rotulo)')
          .replaceFirst('  int _count = 0;', "  static const String rotulo = 'r';\n  int _count = 0;");
      expect((await dataOf(bound, r"Text('${perfil"))['binding'], isTrue);
      expect((await dataOf(bound, 'Text(_ContadorScreenState'))['binding'], isNull);
    });

    test('unknown or stale candidates are refused', () async {
      final Map<String, Object?> refused = await f.edit(stateful, 'bindProperty', <String, Object?>{
        'target': loc(stateful, "Text('Olá')"),
        'name': 'data',
        'candidate': 'naoExiste',
      });
      expect(refused['status'], 'refused');
      expect(refused['code'], 'unknownBinding');
    });

    test('Riverpod: ref.watch in a ConsumerWidget', () async {
      final List<String> all = expressions(await candidates(consumer, "Text('valor')", 'data'));
      expect(all, contains('ref.watch(greetingProvider)'));
      expect(all, contains(r"'${ref.watch(counterProvider)}'"));
      final String out = await f.apply(consumer, 'bindProperty', <String, Object?>{
        'target': loc(consumer, "Text('valor')"),
        'name': 'data',
        'candidate': r"'${ref.watch(@{counterProvider|package:sample_app/state/providers.dart})}'",
      });
      expect(out, has(r"Text('${ref.watch(counterProvider)}')"));
      expect(out, contains("state/providers.dart';"));
    });
  });

  group('state management actions', () {
    Future<List<Map<String, Object?>>> actions(String source, String needle) async {
      final Map<String, Object?> result = await f.engine.eventActions(EngineFixture.screen, content: source, target: loc(source, needle));
      return <Map<String, Object?>>[for (final Object? a in result['actions']! as List<Object?>) (a! as Map).cast<String, Object?>()];
    }

    Future<String> setAction(String source, String needle, String id, {Map<String, String> arguments = const <String, String>{}}) =>
        f.apply(source, 'setEventAction', <String, Object?>{
          'target': loc(source, needle),
          'name': 'onPressed',
          'action': <String, Object?>{'kind': 'state', 'id': id, 'arguments': arguments},
        });

    test('actions offered at a State: setState, ValueNotifier, provider, bloc', () async {
      final List<String> ids = <String>[for (final Map<String, Object?> a in await actions(stateful, 'ElevatedButton(')) a['id']! as String];
      expect(ids, containsAll(<String>[
        'setState:inc:_count',
        'setState:toggle:_ativo',
        'setState:set:_apelido',
        'valueNotifier:inc:cliques',
        'provider:CartModel.add',
        'provider:CartModel.clear',
        'bloc:CounterCubit.increment',
        'bloc:TodoBloc.add:TodoAdded',
        'bloc:TodoBloc.add:TodosCleared',
      ]));
      expect(ids, isNot(contains('provider:CartModel.dispose')), reason: 'framework overrides are not actions');
      expect(ids, isNot(contains('setState:set:perfil')), reason: 'final fields cannot be assigned');
      expect(ids.where((String id) => id.startsWith('riverpod:')), isEmpty);
    });

    test('setState increment', () async {
      final String out = await setAction(stateful, 'ElevatedButton(', 'setState:inc:_count');
      expect(out, has('onPressed: () => setState(() => _count++)'));
    });

    test('provider call with arguments, imports added', () async {
      final String out = await setAction(stateful, 'ElevatedButton(', 'provider:CartModel.add', arguments: <String, String>{'name': "'Café'", 'price': '4.5'});
      expect(out, has("onPressed: () => context.read<CartModel>().add('Café', price: 4.5)"));
      expect(out, contains("import 'package:provider/provider.dart';"));
    });

    test('missing or invalid arguments are refused', () async {
      final Map<String, Object?> missing = await f.edit(stateful, 'setEventAction', <String, Object?>{
        'target': loc(stateful, 'ElevatedButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': 'provider:CartModel.add'},
      });
      expect(missing['code'], 'missingArgument');
      final Map<String, Object?> invalid = await f.edit(stateful, 'setEventAction', <String, Object?>{
        'target': loc(stateful, 'ElevatedButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': 'setState:set:_apelido', 'arguments': <String, Object?>{'value': "'a' +"}},
      });
      expect(invalid['code'], 'invalidExpression');
    });

    test('bloc event (const when possible) and cubit method', () async {
      final String cleared = await setAction(stateful, 'ElevatedButton(', 'bloc:TodoBloc.add:TodosCleared');
      expect(cleared, has('onPressed: () => context.read<TodoBloc>().add(const TodosCleared())'));
      final String added = await setAction(stateful, 'ElevatedButton(', 'bloc:TodoBloc.add:TodoAdded', arguments: <String, String>{'title': "'Pão'"});
      expect(added, has("context.read<TodoBloc>().add(TodoAdded('Pão'))"));
      expect(added, contains("import 'package:flutter_bloc/flutter_bloc.dart';"));
      final String cubit = await setAction(stateful, 'ElevatedButton(', 'bloc:CounterCubit.increment');
      expect(cubit, has('context.read<CounterCubit>().increment()'));
    });

    test('Riverpod notifier methods and invalidate need a WidgetRef', () async {
      final List<String> ids = <String>[for (final Map<String, Object?> a in await actions(consumer, 'TextButton(')) a['id']! as String];
      expect(ids, containsAll(<String>['riverpod:counterProvider.increment', 'riverpod:greetingProvider:invalidate']));
      final String out = await f.apply(consumer, 'setEventAction', <String, Object?>{
        'target': loc(consumer, 'TextButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': 'riverpod:counterProvider.increment'},
      });
      expect(out, has('onPressed: () => ref.read(counterProvider.notifier).increment()'));
    });

    test('an action id from another position is refused', () async {
      final Map<String, Object?> refused = await f.edit(consumer, 'setEventAction', <String, Object?>{
        'target': loc(consumer, 'TextButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': 'setState:inc:_count'},
      });
      expect(refused['code'], 'unknownAction');
    });
  });
}
