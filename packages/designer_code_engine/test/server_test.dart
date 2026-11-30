import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_support.dart';

void main() {
  test('JSON-RPC framing: requests, errors and ordering', () async {
    final StreamController<List<int>> input = StreamController<List<int>>();
    final StreamController<List<int>> output = StreamController<List<int>>();
    final JsonRpcServer server = JsonRpcServer(input: input.stream, output: output.sink);
    server.register('echo', (Map<String, Object?> params) async => params);
    server.register('fail', (_) async => throw EngineException('boom', 'Exploded'));
    server.listen();

    final List<Map<String, Object?>> responses = <Map<String, Object?>>[];
    final List<int> pending = <int>[];
    output.stream.listen((List<int> chunk) {
      pending.addAll(chunk);
      while (true) {
        final String head = latin1.decode(pending.take(64).toList());
        final RegExpMatch? m = RegExp(r'^Content-Length: (\d+)\r\n\r\n').firstMatch(head);
        if (m == null) return;
        final int length = int.parse(m.group(1)!);
        if (pending.length < m.end + length) return;
        responses.add(jsonDecode(utf8.decode(pending.sublist(m.end, m.end + length))) as Map<String, Object?>);
        pending.removeRange(0, m.end + length);
      }
    });

    void send(Map<String, Object?> message) {
      final List<int> body = utf8.encode(jsonEncode(message));
      // Split header and body across chunks to exercise buffering.
      input.add(ascii.encode('Content-Length: ${body.length}\r\n'));
      input.add(<int>[...ascii.encode('\r\n'), ...body.sublist(0, 3)]);
      input.add(body.sublist(3));
    }

    send(<String, Object?>{'jsonrpc': '2.0', 'id': 1, 'method': 'echo', 'params': <String, Object?>{'x': 'ação'}});
    send(<String, Object?>{'jsonrpc': '2.0', 'id': 2, 'method': 'fail'});
    send(<String, Object?>{'jsonrpc': '2.0', 'id': 3, 'method': 'missing'});
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(responses.map((Map<String, Object?> r) => r['id']), <int>[1, 2, 3]);
    expect(responses[0]['result'], <String, Object?>{'x': 'ação'});
    expect(((responses[1]['error']! as Map<String, Object?>)['data']! as Map<String, Object?>)['code'], 'boom');
    expect((responses[2]['error']! as Map<String, Object?>)['code'], -32601);
    await input.close();
  });

  test('JSON-RPC: componentHost and components with only the required params', () async {
    final StreamController<List<int>> input = StreamController<List<int>>();
    final StreamController<List<int>> output = StreamController<List<int>>();
    final JsonRpcServer server = JsonRpcServer(input: input.stream, output: output.sink);
    EngineApi(server).registerAll();
    server.listen();
    final Map<int, Completer<Map<String, Object?>>> waiting = <int, Completer<Map<String, Object?>>>{};
    final List<int> pending = <int>[];
    output.stream.listen((List<int> chunk) {
      pending.addAll(chunk);
      while (true) {
        final String head = latin1.decode(pending.take(64).toList());
        final RegExpMatch? m = RegExp(r'^Content-Length: (\d+)\r\n\r\n').firstMatch(head);
        if (m == null) return;
        final int length = int.parse(m.group(1)!);
        if (pending.length < m.end + length) return;
        final Map<String, Object?> response = jsonDecode(utf8.decode(pending.sublist(m.end, m.end + length))) as Map<String, Object?>;
        pending.removeRange(0, m.end + length);
        waiting.remove(response['id'])?.complete(response);
      }
    });
    int next = 0;
    Future<Map<String, Object?>> call(String method, Map<String, Object?> params) {
      final int id = ++next;
      final Completer<Map<String, Object?>> done = waiting[id] = Completer<Map<String, Object?>>();
      final List<int> body = utf8.encode(jsonEncode(<String, Object?>{'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params}));
      input.add(<int>[...ascii.encode('Content-Length: ${body.length}\r\n\r\n'), ...body]);
      return done.future;
    }

    await call('initialize', <String, Object?>{'projectRoot': EngineFixture.root});
    final String card = p.join(EngineFixture.root, 'lib', 'widgets', 'test_card.dart');
    final Map<String, Object?> host = await call('componentHost', <String, Object?>{'file': card, 'name': 'TestCard'});
    expect(host['error'], isNull, reason: '$host');
    expect((host['result']! as Map)['ok'], isTrue);
    final Map<String, Object?> listed = await call('components', <String, Object?>{'file': card});
    expect(((listed['result']! as Map)['components']! as List<Object?>).map((Object? c) => (c! as Map)['name']), <String>['TestCard']);
    await call('shutdown', <String, Object?>{}).timeout(const Duration(seconds: 5), onTimeout: () => <String, Object?>{});
    await input.close();
  });

  test('entrypoint generator imports the app main and the runtime only', () {
    final ProjectInfo project = ProjectInfo.load(EngineFixture.root);
    final Map<String, Object?> result = const EntrypointGenerator().generate(project, write: false);
    final String content = result['content']! as String;
    expect(content, contains("import 'package:sample_app/main.dart' as app;"));
    expect(content, contains("import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';"));
    expect(content, contains('DesignerBinding.ensureInitialized('));
    expect(content, contains('previews: previews.designerPreviews'));
    expect(content, contains("import 'palette_previews.dart' as previews;"));
    expect(result['relativePath'], '.dart_tool/flutter_designer/designer_main.dart');
    expect(project.assets, contains('assets/logo.png'));
    expect(project.dependsOn('material_ui'), isTrue);
    expect(p.isWithin(project.root, result['path']! as String), isTrue);
    expect(File(p.join(project.root, 'lib', 'main.dart')).existsSync(), isTrue);
  });
}
