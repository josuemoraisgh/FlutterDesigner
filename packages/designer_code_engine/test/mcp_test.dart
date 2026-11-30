import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_support.dart';

/// MCP server for AI agents: protocol, and the static tools (no running app)
/// over a temporary copy of the fixture project (edits really write files).
void main() {
  late Directory temp;
  late AgentWorkspace workspace;
  late McpServer<AgentWorkspace> server;
  int nextId = 0;

  const String screen = '''
import 'package:material_ui/material_ui.dart';

class Contador extends StatefulWidget {
  const Contador({super.key});

  @override
  State<Contador> createState() => _ContadorState();
}

class _ContadorState extends State<Contador> {
  int cliques = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const Text('Olá'),
        ElevatedButton(onPressed: null, child: const Text('Somar')),
      ],
    );
  }
}
''';

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('fd_mcp_');
    final String fixture = EngineFixture.root;
    for (final String file in <String>['pubspec.yaml', 'pubspec.lock', p.join('.dart_tool', 'package_config.json')]) {
      final File target = File(p.join(temp.path, file))..createSync(recursive: true);
      target.writeAsStringSync(File(p.join(fixture, file)).readAsStringSync());
    }
    for (final FileSystemEntity f in Directory(p.join(fixture, 'lib')).listSync(recursive: true)) {
      if (f is! File) continue;
      final String relative = p.relative(f.path, from: fixture);
      File(p.join(temp.path, relative))..createSync(recursive: true)..writeAsStringSync(f.readAsStringSync());
    }
    File(p.join(temp.path, 'flutter_designer.yaml')).writeAsStringSync(File(p.join(fixture, 'flutter_designer.yaml')).readAsStringSync());
    File(p.join(temp.path, 'lib', 'contador.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(screen);
    workspace = AgentWorkspace(projectRoot: temp.path);
    server = McpServer<AgentWorkspace>(
      name: 'flutter-designer',
      title: 'Flutter Designer',
      version: engineVersion,
      tools: designerTools(),
      context: workspace,
      instructions: designerInstructions,
    );
  });

  tearDownAll(() async {
    await workspace.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<Map<String, Object?>> rpc(String method, [Map<String, Object?> params = const <String, Object?>{}]) async =>
      (await server.handle(<String, Object?>{'jsonrpc': '2.0', 'id': ++nextId, 'method': method, 'params': params}))!;

  Future<Map<String, Object?>> tool(String name, [Map<String, Object?> arguments = const <String, Object?>{}]) async {
    final Map<String, Object?> response = await rpc('tools/call', <String, Object?>{'name': name, 'arguments': arguments});
    return (response['result']! as Map).cast<String, Object?>();
  }

  Map<String, Object?> data(Map<String, Object?> result) => (result['structuredContent']! as Map).cast<String, Object?>();

  group('protocol', () {
    test('initialize negotiates the version and carries instructions', () async {
      final Map<String, Object?> init = (await rpc('initialize', <String, Object?>{
        'protocolVersion': '2025-03-26',
        'capabilities': <String, Object?>{},
        'clientInfo': <String, Object?>{'name': 'test', 'version': '1'},
      }))['result']! as Map<String, Object?>;
      expect(init['protocolVersion'], '2025-03-26');
      expect((init['serverInfo']! as Map)['name'], 'flutter-designer');
      expect(init['instructions'], contains('select'));
      final Map<String, Object?> unknownVersion = (await rpc('initialize', <String, Object?>{'protocolVersion': '1999-01-01'}))['result']! as Map<String, Object?>;
      expect(unknownVersion['protocolVersion'], McpServer.supportedProtocolVersions.first);
    });

    test('tools/list: every tool has a JSON schema and read-only hints', () async {
      final List<Object?> tools = ((await rpc('tools/list'))['result']! as Map)['tools']! as List<Object?>;
      final Map<String, Map<String, Object?>> byName = <String, Map<String, Object?>>{
        for (final Object? t in tools) (t! as Map)['name']! as String: (t as Map).cast<String, Object?>(),
      };
      expect(byName.keys, containsAll(<String>['project', 'selection', 'outline', 'describe_widget', 'palette', 'bindings', 'event_actions', 'edit', 'select_widget', 'screenshot', 'hot_reload', 'attach']));
      for (final Map<String, Object?> t in byName.values) {
        expect((t['inputSchema']! as Map)['type'], 'object', reason: '${t['name']}');
      }
      expect((byName['outline']!['annotations']! as Map)['readOnlyHint'], isTrue);
      expect((byName['edit']!['annotations']! as Map)['readOnlyHint'], isFalse);
    });

    test('notifications get no response; unknown methods and tools are errors', () async {
      expect(await server.handle(<String, Object?>{'jsonrpc': '2.0', 'method': 'notifications/initialized'}), isNull);
      expect(((await rpc('resources/unknown'))['error']! as Map)['code'], -32601);
      expect(((await rpc('tools/call', <String, Object?>{'name': 'nope'}))['error']! as Map)['code'], -32602);
    });

    test('serves newline-delimited JSON over a stream', () async {
      final List<String> lines = <String>[];
      final IOSink sink = IOSink(_LineCollector(lines));
      final McpServer<AgentWorkspace> streamed = McpServer<AgentWorkspace>(
        name: 'flutter-designer',
        title: 'Flutter Designer',
        version: engineVersion,
        tools: designerTools(),
        context: workspace,
        input: Stream<List<int>>.fromIterable(<List<int>>[
          utf8.encode('{"jsonrpc":"2.0","id":1,"method":"ping"}\n{"jsonrpc":"2.0","method":"notifications/initialized"}\n'),
          utf8.encode('not json\n'),
        ]),
        output: sink,
      );
      await streamed.serve();
      await sink.flush();
      final List<Map<String, Object?>> messages = <Map<String, Object?>>[
        for (final String l in lines.join().split('\n').where((String l) => l.isNotEmpty)) jsonDecode(l) as Map<String, Object?>,
      ];
      expect(messages.length, 2);
      expect(messages.first['result'], isEmpty);
      expect((messages.last['error']! as Map)['code'], -32700);
    });
  });

  group('tools without a running app', () {
    test('project: dependencies, state management, operations; no live session', () async {
      final Map<String, Object?> project = data(await tool('project'));
      final Map<String, String> learned = <String, String>{
        for (final Object? p in project['packages']! as List<Object?>) (p! as Map)['name']! as String: (p as Map)['learned']! as String,
      };
      expect(learned['provider'], contains('context.watch<T>() (reactive)'));
      expect(learned['provider'], contains('app registers AuthService, CartModel'));
      expect(learned['flutter_mobx'], contains('rebuilds with Observer'));
      expect(learned['get_it'], contains('GetIt.I.get<T>()'));
      expect(learned['flutter_modular'], contains('inject<T>()'));
      expect(learned['flutter_riverpod'], contains('WidgetRef.watch(ProviderListenable) (reactive)'));
      expect(project['operations'], containsAll(<String>['setProperty', 'bindProperty', 'insertWidget']));
      expect(project['liveSession'], isNull);
    });

    test('outline and describe_widget give targets and typed properties', () async {
      final Map<String, Object?> outline = data(await tool('outline', <String, Object?>{'file': 'lib/contador.dart'}));
      final String json = jsonEncode(outline);
      expect(json, contains('"className":"ElevatedButton"'));
      expect(json, isNot(contains('"offset"')));
      final Map<String, Object?> target = EngineFixture.loc(screen, 'ElevatedButton(');
      final Map<String, Object?> described = data(await tool('describe_widget', <String, Object?>{'file': 'lib/contador.dart', ...target}));
      expect((described['node']! as Map)['className'], 'ElevatedButton');
      expect(described['otherProperties'], contains('autofocus: bool'));
      expect((described['events']! as List<Object?>).map((Object? e) => (e! as Map)['name']), contains('onPressed'));
    });

    test('palette filters by query', () async {
      final Map<String, Object?> palette = data(await tool('palette', <String, Object?>{'query': 'cliente'}));
      expect((palette['widgets']! as List<Object?>).map((Object? w) => (w! as Map)['name']), contains('ClienteCard'));
    });

    test('bindings and event_actions at a widget', () async {
      final Map<String, Object?> text = EngineFixture.loc(screen, "Text('Olá')");
      final Map<String, Object?> bindings = data(await tool('bindings', <String, Object?>{'file': 'lib/contador.dart', ...text, 'property': 'data'}));
      expect(jsonEncode(bindings), contains(r"'$cliques'"));
      final Map<String, Object?> button = EngineFixture.loc(screen, 'ElevatedButton(');
      final Map<String, Object?> actions = data(await tool('event_actions', <String, Object?>{'file': 'lib/contador.dart', ...button}));
      expect(jsonEncode(actions), contains('setState:inc:cliques'));
    });

    test('edit: dryRun previews; apply writes the file; refusals write nothing', () async {
      final File file = File(p.join(temp.path, 'lib', 'contador.dart'));
      final Map<String, Object?> text = EngineFixture.loc(screen, "Text('Olá')");
      final Map<String, Object?> preview = data(await tool('edit', <String, Object?>{
        'file': 'lib/contador.dart',
        'operation': 'setProperty',
        'params': <String, Object?>{'target': text, 'name': 'data', 'value': <String, Object?>{'kind': 'literal', 'value': 'Oi'}},
        'dryRun': true,
      }));
      expect(preview['status'], 'preview');
      expect(preview['diff'], contains("+         const Text('Oi'),"));
      expect(file.readAsStringSync(), screen, reason: 'dry run writes nothing');

      final Map<String, Object?> button = EngineFixture.loc(screen, 'ElevatedButton(');
      final Map<String, Object?> applied = data(await tool('edit', <String, Object?>{
        'file': 'lib/contador.dart',
        'operation': 'setEventAction',
        'params': <String, Object?>{'target': button, 'name': 'onPressed', 'action': <String, Object?>{'kind': 'state', 'id': 'setState:inc:cliques'}},
      }));
      expect(applied['status'], 'applied');
      expect(applied['reloaded'], isFalse, reason: 'no running app');
      expect(file.readAsStringSync(), contains('onPressed: () => setState(() => cliques++)'));
      expect(applied['widget'], isA<Map<Object?, Object?>>());

      final Map<String, Object?> refused = await tool('edit', <String, Object?>{
        'file': 'lib/contador.dart',
        'operation': 'setProperty',
        'params': <String, Object?>{'target': text, 'name': 'data', 'value': <String, Object?>{'kind': 'expression', 'source': 'naoExiste'}},
      });
      expect(refused['isError'], isTrue);
      expect(file.readAsStringSync(), isNot(contains('naoExiste')));
    });

    test('files outside the project and unsaved editor files are protected', () async {
      final Map<String, Object?> outside = await tool('outline', <String, Object?>{'file': '../../etc/passwd.dart'});
      expect(outside['isError'], isTrue);
      expect(jsonEncode(outside), contains('outsideProject'));

      final File session = File(p.join(temp.path, SessionSnapshot.relativePath))..createSync(recursive: true);
      session.writeAsStringSync(jsonEncode(<String, Object?>{
        'active': true,
        'runtime': 'designer',
        'mode': 'design',
        'dirtyFiles': <String>[p.join(temp.path, 'lib', 'contador.dart')],
        'selection': <String, Object?>{'file': p.join(temp.path, 'lib', 'contador.dart'), ...EngineFixture.loc(screen, "Text('Olá')"), 'widget': 'Text'},
      }));
      try {
        final Map<String, Object?> dirty = await tool('edit', <String, Object?>{
          'file': 'lib/contador.dart',
          'operation': 'removeProperty',
          'params': <String, Object?>{'target': EngineFixture.loc(screen, 'ElevatedButton('), 'name': 'onPressed'},
        });
        expect(dirty['isError'], isTrue);
        expect(jsonEncode(dirty), contains('unsaved changes'));
        final Map<String, Object?> selection = data(await tool('selection'));
        expect((selection['selection']! as Map)['file'], 'lib/contador.dart');
        expect(((selection['widget']! as Map)['node']! as Map)['className'], 'Text');
        final Map<String, Object?> screenshot = await tool('screenshot');
        expect(screenshot['isError'], isTrue, reason: 'snapshot without a VM service: no live app');
      } finally {
        session.deleteSync();
      }
    });
  });
}

class _LineCollector implements StreamConsumer<List<int>> {
  _LineCollector(this.lines);

  final List<String> lines;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final List<int> chunk in stream) {
      lines.add(utf8.decode(chunk));
    }
  }

  @override
  Future<void> close() async {}
}
