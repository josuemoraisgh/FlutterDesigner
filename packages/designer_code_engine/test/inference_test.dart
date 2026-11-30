import 'dart:io';

import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_support.dart';

/// The pieces of dependency inference, checked one by one against the real
/// packages of the fixture (provider, flutter_bloc, flutter_riverpod, get,
/// get_it, mobx, flutter_mobx, signals, flutter_modular 7).
void main() {
  late EngineFixture f;
  late ProjectInfo project;
  late PackageGraph graph;
  setUpAll(() {
    f = EngineFixture.open();
    project = f.engine.project;
    graph = PackageGraph.load(project);
  });
  tearDownAll(() => f.engine.dispose());

  Future<T> withSession<T>(Future<T> Function(AnalysisSession session) action) =>
      f.engine.workspace.query(p.join(EngineFixture.root, 'lib', 'main.dart'), action);

  group('PackageGraph', () {
    test('relates packages through their own pubspecs, transitively', () {
      expect(graph.related('flutter_bloc', 'provider'), isTrue, reason: 'flutter_bloc depends on provider');
      expect(graph.related('flutter_mobx', 'mobx'), isTrue);
      expect(graph.dependenciesOf('signals_flutter'), contains('preact_signals'), reason: 'transitive');
      expect(graph.related('get_it', 'provider'), isFalse);
    });

    test('third-party excludes the project, the SDK and what the SDK depends on', () {
      expect(graph.isThirdParty('provider'), isTrue);
      expect(graph.isThirdParty('flutter_modular'), isTrue);
      expect(graph.isThirdParty('flutter'), isFalse);
      expect(graph.isThirdParty('material_ui'), isFalse);
      expect(graph.isThirdParty('listen'), isFalse, reason: 'Flutter 3.50 moved ChangeNotifier there');
      expect(graph.isThirdParty('collection'), isFalse);
      expect(graph.isThirdParty(project.name), isFalse);
    });
  });

  group('ProvidedTypes (what the app registers)', () {
    late Map<String, List<InterfaceType>> provided;
    setUpAll(() async => provided = await withSession((AnalysisSession s) => ProvidedTypes.scan(s, project, graph)));

    List<String> names(String key) => <String>[for (final InterfaceType t in provided[key] ?? const <InterfaceType>[]) t.element.name!];

    test('provider widgets (create:/value:), explicit or inferred type arguments', () {
      expect(names('provider'), containsAll(<String>['AuthService', 'CartModel']));
    });

    test('BlocProvider, GetIt.registerSingleton, Get.put', () {
      expect(names('flutter_bloc'), containsAll(<String>['CounterCubit', 'TodoBloc']));
      expect(names('get_it'), contains('Repositorio'));
      expect(names('get'), contains('ContadorController'));
    });

    test('factory tear-offs (`c.add(Catalogo.new)`) and per declaring class', () {
      expect(names('flutter_modular'), containsAll(<String>['Catalogo', 'LojaViewModel']));
      expect(names('flutter_modular/ModularContext'), contains('Catalogo'));
      expect(names('flutter_modular/Scoped'), contains('LojaViewModel'));
      expect(names('flutter_modular/Scoped'), <String>['LojaViewModel'], reason: 'not the bound ChangeNotifier of an un-inferable T');
    });

    test('route builders and core types are not state', () {
      for (final List<InterfaceType> types in provided.values) {
        for (final InterfaceType t in types) {
          expect(FlutterTypes.isWidget(t), isFalse, reason: '${t.element.name}');
          expect(t.element.library.uri.toString().startsWith('dart:'), isFalse);
        }
      }
    });

    test('remembers which library declared each registration API', () {
      final Map<String, Set<String>> libraries = ProvidedTypes.registrationLibraries[provided]!;
      final InterfaceType page = provided['flutter_modular/Scoped']!.single;
      expect(libraries[ProvidedTypes.keyOf(page)], contains(startsWith('package:flutter_modular/')));
    });
  });

  group('StateApis (lookups, keys, wrappers found by shape)', () {
    late StateApis apis;
    setUpAll(() async => apis = await withSession((AnalysisSession s) => StateApis.load(s, project, graph)));

    TypeLookup? lookup(List<TypeLookup> list, String package, String name) {
      for (final TypeLookup l in list) {
        if (l.package == package && l.name == name) return l;
      }
      return null;
    }

    test('BuildContext lookups `T m<T>()`: reactive by name', () {
      expect(lookup(apis.contextLookups, 'provider', 'watch')!.reactive, isTrue);
      expect(lookup(apis.contextLookups, 'provider', 'read')!.reactive, isFalse);
      expect(lookup(apis.contextLookups, 'flutter_modular', 'watch'), isNotNull);
      expect(lookup(apis.contextLookups, 'get', 'responsiveValue'), isNull, reason: 'takes T arguments: a chooser, not a lookup');
    });

    test('global lookups: top-level functions, singletons, extension methods on them', () {
      expect(lookup(apis.globalLookups, 'flutter_modular', 'inject')!.template, contains('inject|'));
      expect(lookup(apis.globalLookups, 'get_it', 'get')!.template, contains('GetIt|'));
      expect(lookup(apis.globalLookups, 'get', 'find')!.template, contains('@{Get|'), reason: 'Get is a top-level variable; find comes from an extension');
    });

    test('imports come from the declaring package when it is a direct dependency', () {
      expect(lookup(apis.contextLookups, 'provider', 'watch')!.template, contains('|package:provider/'));
    });

    test('key lookups on handles: WidgetRef.watch/read (value) and invalidate (action)', () {
      final List<KeyLookup> ref = <KeyLookup>[for (final KeyLookup k in apis.keyLookups) if (k.handle.name == 'WidgetRef') k];
      final Map<String, KeyLookup> byName = <String, KeyLookup>{for (final KeyLookup k in ref) k.method: k};
      expect(byName['watch']!.reactive, isTrue);
      expect(byName['read']!.returnsValue, isTrue);
      expect(byName['invalidate']!.returnsValue, isFalse);
      for (final KeyLookup k in apis.keyLookups) {
        expect(graph.isThirdParty(PackageGraph.packageOf(k.key)), isTrue, reason: 'keys are package types, never Object: ${k.handle.name}.${k.method}');
      }
    });

    test('tracking wrappers: Observer, Obx, SignalBuilder (not deprecated Watch)', () {
      final Map<String, TrackingWrapper> byWidget = <String, TrackingWrapper>{for (final TrackingWrapper w in apis.wrappers) w.widget: w};
      expect(byWidget['Observer']!.template, contains(r'builder: (context) => $child'));
      expect(byWidget['Obx']!.template, contains(r'(() => $child)'));
      expect(byWidget.keys, contains('SignalBuilder'));
      expect(byWidget.keys, isNot(contains('Watch')));
    });
  });

  group('Reactivity', () {
    late Reactivity reactivity;
    late Map<String, InterfaceElement> classes;
    setUpAll(() async {
      await withSession((AnalysisSession s) async {
        reactivity = Reactivity(await StateApis.load(s, project, graph), graph);
        final ProjectSymbols symbols = await ProjectSymbols.load(s, project);
        classes = <String, InterfaceElement>{for (final InterfaceElement c in symbols.classes) c.name!: c};
        return null;
      });
    });

    test('a tracking wrapper only for values of a related package', () {
      expect(reactivity.trackerFor(classes['CarrinhoStore']!.thisType)?.widget, 'Observer');
      expect(reactivity.trackerFor(classes['ContadorController']!.thisType)?.widget, 'Obx');
      expect(reactivity.trackerFor(classes['CartModel']!.thisType), isNull, reason: 'a ChangeNotifier is SDK reactivity');
      expect(reactivity.trackerFor(classes['AuthService']!.thisType), isNull);
    });

    test('state objects: tracked, Listenable, Stream, Future', () {
      expect(reactivity.isStateObject(classes['CartModel']!.thisType), isTrue);
      expect(reactivity.isStateObject(classes['CarrinhoStore']!.thisType), isTrue);
      expect(reactivity.isStateObject(classes['AuthService']!.thisType), isFalse);
    });
  });

  group('recipes (optional corrections)', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('fd_recipes_'));
    tearDown(() => temp.deleteSync(recursive: true));

    ProjectInfo projectWith(String yaml, {String lock = ''}) {
      File(p.join(temp.path, 'pubspec.yaml')).writeAsStringSync('name: app\ndependencies:\n  flutter:\n    sdk: flutter\n  provider: any\n');
      File(p.join(temp.path, 'flutter_designer.yaml')).writeAsStringSync(yaml);
      if (lock.isNotEmpty) File(p.join(temp.path, 'pubspec.lock')).writeAsStringSync(lock);
      return ProjectInfo.load(temp.path);
    }

    test('nothing built in: inference needs no recipe', () {
      final RecipeCatalog catalog = RecipeCatalog.load(projectWith('widgets: []\n'));
      expect(catalog.recipes, isEmpty);
      expect(catalog.problems, isEmpty);
    });

    test('the project adds recipes; invalid ones are reported, not fatal', () {
      final RecipeCatalog catalog = RecipeCatalog.load(projectWith('''
state:
  - id: myStore
    packages: [flutter]
    subjects:
      - extends: AppStore@app
    bind: "{T}.instance"
  - id: broken
    packages: [flutter]
    subjects:
      - nope: 1
'''));
      expect(<String>[for (final StateRecipe r in catalog.recipes) r.id], <String>['myStore']);
      expect(catalog.recipes.single.origin, 'project');
      expect(catalog.problems.single, contains('Unknown subject selector'));
    });

    test('recipes apply only to dependencies present, in matching versions', () {
      const String recipes = '''
state:
  - id: needsBloc
    packages: [flutter_bloc]
    subjects: [{provided: [flutter_bloc]}]
  - id: provider6
    packages: [provider]
    versions: {provider: "^6.0.0"}
    subjects: [{provided: [provider]}]
  - id: provider7
    packages: [provider]
    versions: {provider: ">=7.0.0"}
    subjects: [{provided: [provider]}]
''';
      const String lock = 'packages:\n  provider:\n    version: "6.1.5"\n';
      final RecipeCatalog catalog = RecipeCatalog.load(projectWith(recipes, lock: lock));
      expect(<String>[for (final StateRecipe r in catalog.recipes) r.id], <String>['provider6']);
    });

    test('a later source overrides by id; enabled: false removes', () {
      final RecipeCatalog catalog = RecipeCatalog.load(projectWith('''
state:
  - id: a
    packages: [flutter]
    subjects: [{scope: Foo@app}]
  - id: a
    label: Second
    packages: [flutter]
    subjects: [{scope: Foo@app}]
  - id: b
    packages: [flutter]
    subjects: [{scope: Foo@app}]
  - id: b
    enabled: false
'''));
      expect(<String>[for (final StateRecipe r in catalog.recipes) r.label], <String>['Second']);
    });

    test('the fixture project teaches its own AppStore convention', () async {
      const String screen = '''
import 'package:material_ui/material_ui.dart';

class X extends StatelessWidget {
  const X({super.key});

  @override
  Widget build(BuildContext context) => TextButton(onPressed: null, child: Text('a'));
}
''';
      final Map<String, Object?> result = await f.engine.eventActions(EngineFixture.screen, content: screen, target: EngineFixture.loc(screen, 'TextButton('));
      final List<String> ids = <String>[for (final Object? a in result['actions']! as List<Object?>) (a! as Map)['id']! as String];
      expect(ids, contains('appStore:AppStore.limpar'));
    });
  });
}
