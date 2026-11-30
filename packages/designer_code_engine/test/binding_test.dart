import 'package:test/test.dart';

import 'phase2_test.dart' show has;
import 'test_support.dart';

/// Data binding (§20) and event actions (§31/§32) inferred from the
/// project's code and its dependencies — no annotations, no per-package
/// knowledge. The fixture depends on provider, flutter_bloc, flutter_riverpod,
/// get, get_it, mobx/flutter_mobx, signals and flutter_modular (7) and wires
/// them in lib/app_providers.dart and lib/modular_app.dart.
void main() {
  late EngineFixture f;
  setUpAll(() => f = EngineFixture.open());
  tearDownAll(() => f.engine.dispose());

  Map<String, Object?> loc(String s, String n, {int occurrence = 0}) => EngineFixture.loc(s, n, occurrence: occurrence);

  const String stateful = '''
import 'package:material_ui/material_ui.dart';

import '../state/mobx_store.dart';
import '../widgets/cliente_card.dart';

class Perfil {
  const Perfil(this.nome, this.idade);
  final String nome;
  final int idade;
}

class ContadorScreen extends StatefulWidget {
  const ContadorScreen({super.key, required this.titulo, this.onSalvar});

  final String titulo;
  final VoidCallback? onSalvar;

  @override
  State<ContadorScreen> createState() => _ContadorScreenState();
}

class _ContadorScreenState extends State<ContadorScreen> {
  int _count = 0;
  bool _ativo = false;
  String? _apelido;
  final Perfil perfil = const Perfil('Ana', 30);
  final ValueNotifier<int> cliques = ValueNotifier<int>(0);
  final CarrinhoStore carrinho = CarrinhoStore();

  void recarregar() {}

  @override
  Widget build(BuildContext context) {
    final List<Pedido> pedidos = const <Pedido>[];
    return Column(
      children: [
        Text('Olá'),
        ElevatedButton(onPressed: null, child: const Text('Somar')),
        SizedBox(width: 10),
        Container(color: null),
        Switch(value: false, onChanged: null),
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

  Future<List<Map<String, Object?>>> actions(String source, String needle) async {
    final Map<String, Object?> result = await f.engine.eventActions(EngineFixture.screen, content: source, target: loc(source, needle));
    return <Map<String, Object?>>[for (final Object? a in result['actions']! as List<Object?>) (a! as Map).cast<String, Object?>()];
  }

  Future<List<String>> actionIds(String source, String needle) async =>
      <String>[for (final Map<String, Object?> a in await actions(source, needle)) a['id']! as String];

  Future<String> bind(String source, String needle, String name, String candidate, {int occurrence = 0}) => f.apply(source, 'bindProperty', <String, Object?>{
    'target': loc(source, needle, occurrence: occurrence),
    'name': name,
    'candidate': candidate,
  });

  Future<String> act(String source, String needle, String id, {Map<String, String> arguments = const <String, String>{}}) =>
      f.apply(source, 'setEventAction', <String, Object?>{
        'target': loc(source, needle),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': id, 'arguments': arguments},
      });

  group('values in scope', () {
    test('adapted idiomatically to a String parameter', () async {
      final List<Map<String, Object?>> list = await candidates(stateful, "Text('Olá')", 'data');
      final List<String> all = expressions(list);
      expect(all, containsAll(<String>['widget.titulo', 'perfil.nome', "_apelido ?? ''", r"'$_count'", r"'${perfil.idade}'", r"'${pedidos.length}'"]));
      expect(byExpression(list, 'widget.titulo')['group'], 'Widget');
      expect(byExpression(list, 'perfil.nome')['group'], 'State');
      expect(byExpression(list, r"'$_count'")['conversion'], 'toString');
      expect(byExpression(list, "_apelido ?? ''")['conversion'], 'default');
    });

    test('noise is excluded: handles, framework plumbing, bool as text, String internals', () async {
      final List<String> all = expressions(await candidates(stateful, "Text('Olá')", 'data'));
      expect(all, isNot(contains('context')));
      expect(all.where((String e) => e.contains('.mounted') || e.contains('hasListeners') || e.contains('isClosed')), isEmpty);
      expect(all, isNot(contains(r"'$_ativo'")), reason: 'booleans are not shown as text');
      expect(all.where((String e) => e.contains('.length.') || e.contains('runes') || e.contains('reversed')), isEmpty);
      expect(all.where((String e) => e.contains('Localizations') || e.contains('fontFamily')), isEmpty, reason: 'framework strings are not app text');
    });

    test('loop variables, numeric adaptation and nested property types', () async {
      expect(expressions(await candidates(stateful, "Text('x')", 'data')), contains('p.codigo'));
      final List<String> width = expressions(await candidates(stateful, 'SizedBox(width', 'width'));
      expect(width, contains('_count.toDouble()'));
      expect(width, isNot(contains('widget.titulo')));
      expect(expressions(await candidates(stateful, "Text('Olá')", 'fontSize', path: <String>['style'])), contains('_count.toDouble()'));
    });

    test('a ValueNotifier field rebuilds through ListenableBuilder', () async {
      final Map<String, Object?> c = byExpression(await candidates(stateful, "Text('Olá')", 'data'), r"'${cliques.value}'");
      expect(c['group'], 'Listenable');
      expect(c['wrapsWith'], 'ListenableBuilder(cliques)');
      final Map<String, Object?> result = await f.edit(stateful, 'bindProperty', <String, Object?>{
        'target': loc(stateful, "Text('Olá')"),
        'name': 'data',
        'candidate': c['id'],
      });
      expect(result['status'], 'ok', reason: '$result');
      final String out = result['newContent']! as String;
      expect(out, has(r"ListenableBuilder(listenable: cliques, builder: (context, _) => Text('${cliques.value}'))"));
      final Map<String, Object?> anchor = result['anchor']! as Map<String, Object?>;
      expect(out.substring(anchor['offset']! as int).startsWith('Text('), isTrue, reason: 'the bound widget stays selected');
    });

    test('bindProperty writes the expression; const contexts are repaired', () async {
      expect(await bind(stateful, "Text('Olá')", 'data', 'widget.titulo'), has('Text(widget.titulo)'));
      final String counted = await bind(stateful, "Text('Somar')", 'data', r"'$_count'");
      expect(counted, has(r"child: Text('$_count')"));
      expect(counted, isNot(contains(r"const Text('$_count')")));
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
  });

  group('state inferred from the dependencies (no recipes)', () {
    test('provider: any provided class (not only ChangeNotifier), read reactively', () async {
      final List<Map<String, Object?>> list = await candidates(stateful, "Text('Olá')", 'data');
      final Map<String, Object?> auth = byExpression(list, 'context.watch<AuthService>().usuario');
      expect(auth['group'], 'provider');
      expect(auth['reactive'], isTrue);
      expect(expressions(list), contains('context.watch<CartModel>().summary'));
      final String out = await bind(stateful, "Text('Olá')", 'data', auth['id']! as String);
      expect(out, has('Text(context.watch<AuthService>().usuario)'));
      expect(out, contains("import 'package:provider/provider.dart';"), reason: 'imported from the declaring package (a direct dependency)');
      expect(out, isNot(contains('flutter_bloc')));
    });

    test('flutter_bloc: blocs provided by BlocProvider, read with provider lookups; state only', () async {
      final List<String> all = expressions(await candidates(stateful, "Text('Olá')", 'data'));
      expect(all, containsAll(<String>[r"'${context.watch<CounterCubit>().state}'", r"'${context.watch<TodoBloc>().state.count}'"]));
      expect(all.where((String e) => e.contains('isClosed') || e.contains('.stream')), isEmpty);
    });

    test('get_it: registered singletons, read once (not reactive)', () async {
      final Map<String, Object?> c = byExpression(await candidates(stateful, "Text('Olá')", 'data'), r"'${GetIt.I.get<Repositorio>().total}'");
      expect(c['group'], 'get_it');
      expect(c['reactive'], isFalse);
    });

    test('GetX: Get.find of what Get.put registered, wrapped in Obx; Rx plumbing hidden', () async {
      final List<Map<String, Object?>> list = await candidates(stateful, "Text('Olá')", 'data');
      final Map<String, Object?> c = byExpression(list, r"'${Get.find<ContadorController>().total.value}'");
      expect(c['wrapsWith'], 'Obx(Get.find<ContadorController>())');
      expect(expressions(list).where((String e) => e.contains('responsiveValue') || e.contains('.subject') || e.contains('listeners')), isEmpty);
      final String out = await bind(stateful, "Text('Olá')", 'data', c['id']! as String);
      expect(out, has(r"Obx(() => Text('${Get.find<ContadorController>().total.value}'))"));
      expect(out, contains("import 'package:get/get.dart';"));
    });

    test('flutter_modular 7: module binds via inject, page state via context.watch', () async {
      final List<String> all = expressions(await candidates(stateful, "Text('Olá')", 'data'));
      expect(all, contains('inject<Catalogo>().nome'));
      expect(all, contains(r"'${context.watch<LojaViewModel>().itens}'"));
      expect(all.where((String e) => e.contains('context.watch<Catalogo>') || e.contains('inject<LojaViewModel>')), isEmpty,
          reason: 'lookups pair with registrations declared in the same library');
    });

    test('MobX: a store in scope is observed through Observer; store plumbing hidden', () async {
      final List<Map<String, Object?>> list = await candidates(stateful, "Text('Olá')", 'data');
      final Map<String, Object?> c = byExpression(list, r"'${carrinho.itens.value}'");
      expect(c['wrapsWith'], 'Observer(carrinho)');
      expect(expressions(list).where((String e) => e.contains('carrinho.context') || e.contains('nonObservable') || e.contains('itens.name')), isEmpty);
      final String out = await bind(stateful, "Text('Olá')", 'data', c['id']! as String);
      expect(out, has(r"Observer(builder: (context) => Text('${carrinho.itens.value}'))"));
      expect(out, contains("import 'package:flutter_mobx/flutter_mobx.dart';"));
    });

    test('signals: a global signal of another file, through SignalBuilder; internals hidden', () async {
      final List<Map<String, Object?>> list = await candidates(stateful, "Text('Olá')", 'data');
      final Map<String, Object?> c = byExpression(list, r"'${contagem.value}'");
      expect(c['wrapsWith'], 'SignalBuilder(contagem)');
      expect(expressions(list).where((String e) => e.startsWith(r"'${contagem.") && !e.contains('.value')), isEmpty);
      final String out = await bind(stateful, "Text('Olá')", 'data', c['id']! as String);
      expect(out, has(r"SignalBuilder(builder: (context) => Text('${contagem.value}'))"));
      expect(out, contains('signals_state.dart'));
    });

    test('Riverpod: keys watched through the WidgetRef in scope; no refresh, no metadata', () async {
      final List<String> all = expressions(await candidates(consumer, "Text('valor')", 'data'));
      expect(all, containsAll(<String>['ref.watch(greetingProvider)', r"'${ref.watch(counterProvider)}'"]));
      expect(all.where((String e) => e.contains('refresh') || e.contains('.origin') || e.contains('.exists')), isEmpty);
      expect(expressions(await candidates(stateful, "Text('Olá')", 'data')).where((String e) => e.contains('ref.')), isEmpty,
          reason: 'no WidgetRef in a plain State');
      final String out = await bind(consumer, "Text('valor')", 'data', r"'${ref.watch(@{counterProvider|package:sample_app/state/providers.dart})}'");
      expect(out, has(r"Text('${ref.watch(counterProvider)}')"));
      expect(out, contains("state/providers.dart';"));
    });

    test('project singletons are inferred too (AppStore.instance)', () async {
      expect(expressions(await candidates(stateful, "Text('Olá')", 'data')), contains('AppStore.instance.titulo'));
    });

    test('BuildContext data: theme colors, media query sizes, package extension getters', () async {
      final List<Map<String, Object?>> colorList = await candidates(stateful, 'Container(color', 'color');
      final List<String> colors = expressions(colorList);
      expect(colors, contains('Theme.of(context).colorScheme.primary'));
      expect(colors.where((String e) => e.startsWith('AppBarTheme.of') || e.startsWith('context.theme')), isEmpty,
          reason: 'component-theme accessors and package aliases of Theme.of are redundant');
      expect(colors.where((String e) => e.split('.').length > 4), isEmpty, reason: 'SDK data stays shallow');
      expect(expressions(await candidates(stateful, 'SizedBox(width', 'width')), contains('MediaQuery.sizeOf(context).width'));
      final List<String> flags = expressions(await candidates(stateful, 'Switch(', 'value'));
      expect(flags, contains('context.isDarkMode'), reason: 'GetX BuildContext extension getter');
      expect(flags.where((String e) => e.contains('ProviderScope') || e.contains('RouterOutlet')), isEmpty, reason: 'package machinery is not data');
      final String id = byExpression(colorList, 'Theme.of(context).colorScheme.primary')['id']! as String;
      expect(await bind(stateful, 'Container(color', 'color', id), has('Container(color: Theme.of(context).colorScheme.primary)'));
    });
  });

  group('event actions', () {
    test('everything inferred is offered, with ids naming the package that provides it', () async {
      final List<String> ids = await actionIds(stateful, 'ElevatedButton(');
      expect(ids, containsAll(<String>[
        'setState:inc:_count',
        'setState:toggle:_ativo',
        'setState:set:_apelido',
        'Listenable:inc:cliques',
        'provider:AuthService.sair',
        'provider:CartModel.add',
        'provider:CartModel.clear',
        'provider:CounterCubit.increment',
        'provider:TodoBloc.add(TodoAdded)',
        'provider:TodoBloc.add(TodosCleared)',
        'get_it:Repositorio.recarregar',
        'get:ContadorController.somar',
        'flutter_modular:Catalogo.sincronizar',
        'flutter_modular:LojaViewModel.adicionar',
        'flutter_mobx:carrinho.adicionar',
        'signals_flutter:inc:contagem',
        'appStore:AppStore.limpar',
        'call:widget.onSalvar',
        'method:recarregar',
        'accessor:Navigator.of(context).pop',
        'accessor:Scaffold.of(context).openDrawer',
      ]));
    });

    test('never offered: lifecycle, protected members, final fields, framework callbacks', () async {
      final List<String> ids = await actionIds(stateful, 'ElevatedButton(');
      expect(ids.where((String id) => id.endsWith('.dispose') || id.contains('emit') || id.endsWith('.close')), isEmpty);
      expect(ids, isNot(contains('setState:set:perfil')));
      expect(ids.where((String id) => id.contains(RegExp(r'\.(did|handle|perform|markNeeds|flush)'))), isEmpty);
      expect(ids.where((String id) => id.startsWith('flutter_riverpod:')), isEmpty, reason: 'no WidgetRef in a plain State');
    });

    test('setState increment', () async {
      expect(await act(stateful, 'ElevatedButton(', 'setState:inc:_count'), has('onPressed: () => setState(() => _count++)'));
    });

    test('provider call with arguments; provider imported', () async {
      final String out = await act(stateful, 'ElevatedButton(', 'provider:CartModel.add', arguments: <String, String>{'name': "'Café'", 'price': '4.5'});
      expect(out, has("onPressed: () => context.read<CartModel>().add('Café', price: 4.5)"));
      expect(out, contains("import 'package:provider/provider.dart';"));
    });

    test('bloc events: one action per concrete event, const when possible', () async {
      expect(await act(stateful, 'ElevatedButton(', 'provider:TodoBloc.add(TodosCleared)'), has('context.read<TodoBloc>().add(const TodosCleared())'));
      expect(await act(stateful, 'ElevatedButton(', 'provider:TodoBloc.add(TodoAdded)', arguments: <String, String>{'title': "'Pão'"}),
          has("context.read<TodoBloc>().add(TodoAdded('Pão'))"));
      expect(await act(stateful, 'ElevatedButton(', 'provider:CounterCubit.increment'), has('context.read<CounterCubit>().increment()'));
    });

    test('GetX, get_it, Modular, MobX, signals, callbacks, SDK commands generate their own idioms', () async {
      final Map<String, String> expected = <String, String>{
        'get:ContadorController.somar': 'Get.find<ContadorController>().somar()',
        'get_it:Repositorio.recarregar': 'GetIt.I.get<Repositorio>().recarregar()',
        'flutter_modular:Catalogo.sincronizar': 'inject<Catalogo>().sincronizar()',
        'flutter_modular:LojaViewModel.adicionar': 'context.read<LojaViewModel>().adicionar()',
        'flutter_mobx:carrinho.adicionar': 'carrinho.adicionar()',
        'signals_flutter:inc:contagem': 'contagem.value++',
        'Listenable:inc:cliques': 'cliques.value++',
        'call:widget.onSalvar': 'widget.onSalvar?.call()',
        'accessor:Navigator.of(context).pop': 'Navigator.of(context).pop()',
      };
      for (final MapEntry<String, String> e in expected.entries) {
        expect(await act(stateful, 'ElevatedButton(', e.key), has('onPressed: () => ${e.value}'), reason: e.key);
      }
    });

    test('Riverpod: notifier methods via ref.read(provider.notifier), invalidate', () async {
      final List<String> ids = await actionIds(consumer, 'TextButton(');
      expect(ids, containsAll(<String>['flutter_riverpod:counterProvider.notifier.increment', 'flutter_riverpod:greetingProvider.invalidate']));
      expect(ids.where((String id) => id.contains('refresh')), isEmpty);
      final String out = await f.apply(consumer, 'setEventAction', <String, Object?>{
        'target': loc(consumer, 'TextButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': 'flutter_riverpod:counterProvider.notifier.increment'},
      });
      expect(out, has('onPressed: () => ref.read(counterProvider.notifier).increment()'));
    });

    test('missing, invalid or foreign action ids are refused', () async {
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
      final Map<String, Object?> foreign = await f.edit(consumer, 'setEventAction', <String, Object?>{
        'target': loc(consumer, 'TextButton('),
        'name': 'onPressed',
        'action': <String, Object?>{'kind': 'state', 'id': 'setState:inc:_count'},
      });
      expect(foreign['code'], 'unknownAction');
    });
  });
}
