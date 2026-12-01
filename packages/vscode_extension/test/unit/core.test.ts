import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { selectionContextMarkdown } from '../../src/core/agents/selectionContext';
import {
  declarationLine,
  describeHostFailure,
  describeRequirements,
  isRunnable,
  orderByRecent,
  parseMissing,
  pushRecent,
} from '../../src/core/components/components';
import { ObservableSession, SessionBridge, SessionSnapshot } from '../../src/core/agents/sessionBridge';
import { checkFlutterVersion, compareVersions, MINIMUM_FLUTTER_VERSION } from '../../src/core/compat/flutterVersion';
import { changedProfiles, dependencyState, PackageProfile, profileSummary, pubspecDependencies, resolvedPackages } from '../../src/core/project/dependencySync';
import { chooseDtd, devToolsPageUrl, DevToolsServer, parseDevToolsStarted } from '../../src/core/devtools/devtools';
import { Emitter } from '../../src/core/events';
import { FramedJsonRpcClient, RpcError } from '../../src/core/engine/framedJsonRpc';
import { EditHistory } from '../../src/core/history/editHistory';
import { ConsoleLogger } from '../../src/core/logger';
import { Events, Methods, PROTOCOL_VERSION } from '../../src/core/runtime/protocol';
import { minimalDiff, positionAt } from '../../src/core/text/textDiff';
import { VmServiceClient } from '../../src/core/vmService/vmServiceClient';

test('pubspec dependencies: both sections, comments, nested maps ignored', () => {
  const pubspec = [
    'name: app # the app',
    'dependencies:',
    '  flutter:',
    '    sdk: flutter',
    '  provider: ^6.1.0   # state',
    '  flutter_modular:',
    '    version: ^7.0.0',
    '  # get: ^4.0.0',
    'dev_dependencies:',
    '  flutter_test:',
    '    sdk: flutter',
    'flutter:',
    '  uses-material-design: true',
  ].join('\n');
  assert.deepEqual(pubspecDependencies(pubspec), ['flutter', 'provider', 'flutter_modular', 'flutter_test']);
  assert.deepEqual([...resolvedPackages('{"packages":[{"name":"provider"},{"name":"flutter"}]}')], ['provider', 'flutter']);
  assert.equal(resolvedPackages('not json').size, 0);
});

test('dependency state: never resolved, missing package, pubspec newer, up to date', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'fd-deps-'));
  try {
    fs.writeFileSync(path.join(root, 'pubspec.yaml'), 'name: app\ndependencies:\n  provider: any\n');
    assert.equal(dependencyState(root).status, 'stale', 'no package_config yet');
    fs.mkdirSync(path.join(root, '.dart_tool'));
    const config = path.join(root, '.dart_tool', 'package_config.json');
    fs.writeFileSync(config, '{"packages":[]}');
    const missing = dependencyState(root);
    assert.equal(missing.status, 'stale');
    assert.deepEqual((missing as { missing: string[] }).missing, ['provider']);
    fs.writeFileSync(config, '{"packages":[{"name":"provider"}]}');
    assert.equal(dependencyState(root).status, 'upToDate');
    const later = new Date(Date.now() + 5000);
    fs.utimesSync(path.join(root, 'pubspec.yaml'), later, later);
    assert.equal(dependencyState(root).status, 'stale', 'pubspec edited after pub get');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('package profiles: changes are new packages or new versions; summary reads naturally', () => {
  const profile = (name: string, version: string, extra: Partial<PackageProfile> = {}): PackageProfile => ({
    name,
    version,
    direct: true,
    widgetCount: 0,
    widgets: [],
    state: { lookups: [], keys: [], wrappers: [], registered: [] },
    accessors: [],
    recipes: [],
    ...extra,
  });
  const before = [profile('provider', '6.1.0')];
  const after = [profile('provider', '6.1.0'), profile('get_it', '9.0.0'), { ...profile('dio', '5.0.0'), direct: false }];
  assert.deepEqual(changedProfiles(undefined, after), [], 'first analysis is not a change');
  assert.deepEqual(changedProfiles(before, after).map((p) => p.name), ['get_it'], 'transitive packages are not announced');
  assert.deepEqual(changedProfiles(before, [profile('provider', '6.2.0')]).map((p) => p.name), ['provider']);
  const rich = profile('flutter_mobx', '2.4.0', {
    widgetCount: 3,
    state: { lookups: [], keys: [], wrappers: ['Observer'], registered: [] },
  });
  assert.equal(profileSummary(rich), '3 widgets · rebuilds with Observer');
  assert.equal(profileSummary(profile('meta', '1.0.0')), 'nothing designer-relevant found');
});

test('Flutter version floor: 3.50 and newer are supported', () => {
  assert.equal(MINIMUM_FLUTTER_VERSION, '3.50.0');
  assert.equal(compareVersions('3.50.1', '3.50.0'), 1);
  assert.equal(compareVersions('3.50.0-1.0.pre', '3.50.0'), 0);
  assert.equal(compareVersions('3.9.0', '3.50.0'), -1, 'numeric, not lexicographic');
  assert.equal(compareVersions('4.0.0', '3.50.0'), 1);
  assert.equal(checkFlutterVersion({ version: '3.50.1' }).status, 'supported');
  const old = checkFlutterVersion({ version: '3.47.0' });
  assert.equal(old.status, 'unsupported');
  assert.match((old as { message: string }).message, /3\.50\.0 or newer/);
  assert.equal(checkFlutterVersion(undefined).status, 'unknown');
});

test('session bridge publishes selection, mode and dirty files; inactive on dispose', async () => {
  const selection = new Emitter<any>();
  const mode = new Emitter<any>();
  const fake = {
    selection: undefined as any,
    mode: 'design',
    onDidChangeSelection: selection.event,
    onDidChangeMode: mode.event,
  };
  const written: SessionSnapshot[] = [];
  const bridge = new SessionBridge(
    fake as unknown as ObservableSession,
    { write: (s) => written.push(s) },
    { projectRoot: '/app', vmServiceUri: 'ws://127.0.0.1:1/x=/ws', runtime: 'designer' },
    () => ['/app/lib/main.dart'],
  );
  assert.equal(written.length, 1, 'published on start');
  assert.equal(written[0].selection, null);
  const mainUri = pathToFileURL(path.resolve('/app/lib/main.dart')).toString();
  fake.selection = {
    node: { type: 'ElevatedButton', location: { file: mainUri, line: 10, column: 7 } },
    additional: [{ type: 'Text', location: { file: mainUri, line: 12, column: 9 } }],
  };
  selection.fire(fake.selection);
  await new Promise((r) => setTimeout(r, 150));
  const last = written[written.length - 1];
  assert.equal(last.selection?.widget, 'ElevatedButton');
  assert.equal(last.selection?.file, path.resolve('/app/lib/main.dart'), 'plain file path for agents');
  assert.equal(last.selection?.line, 10);
  assert.equal(last.selection?.additional[0].widget, 'Text');
  assert.deepEqual(last.dirtyFiles, ['/app/lib/main.dart']);
  assert.equal(last.vmServiceUri, 'ws://127.0.0.1:1/x=/ws');
  bridge.dispose();
  const final = written[written.length - 1];
  assert.equal(final.active, false);
  assert.equal(final.vmServiceUri, undefined, 'no URI once the session ended');
});

test('selection context markdown gives agents the target and the source', () => {
  const md = selectionContextMarkdown({
    relativePath: 'lib/main.dart',
    line: 10,
    column: 7,
    widget: 'ElevatedButton',
    ancestors: ['Column', 'Padding'],
    source: "ElevatedButton(onPressed: salvar, child: const Text('Salvar'))",
  });
  assert.match(md, /`ElevatedButton` at lib\/main\.dart:10:7/);
  assert.match(md, /Inside: Column › Padding/);
  assert.match(md, /```dart\nElevatedButton/);
  assert.match(md, /\{"file": "lib\/main\.dart", "line": 10, "column": 7\}/);
});

test('minimalDiff finds the smallest replacement', () => {
  assert.deepEqual(minimalDiff('width: 100,', 'width: 200,'), { offset: 7, length: 1, replacement: '2' });
  assert.deepEqual(minimalDiff('abc', 'abc'), { offset: 3, length: 0, replacement: '' });
  assert.deepEqual(minimalDiff('', 'x'), { offset: 0, length: 0, replacement: 'x' });
  assert.deepEqual(positionAt('a\nbc\nd', 4), { line: 1, character: 2 });
});

test('history coalesces consecutive edits of the same property', () => {
  const h = new EditHistory(1000);
  h.push({ label: 'w', path: 'f', before: 'A', after: 'B', coalesceKey: 'k', time: 0 });
  h.push({ label: 'w', path: 'f', before: 'B', after: 'C', coalesceKey: 'k', time: 500 });
  h.push({ label: 'w', path: 'f', before: 'C', after: 'D', coalesceKey: 'k', time: 900 });
  assert.equal(h.peekUndo()?.before, 'A');
  assert.equal(h.peekUndo()?.after, 'D');
  h.push({ label: 'h', path: 'f', before: 'D', after: 'E', coalesceKey: 'other', time: 950 });
  h.push({ label: 'h', path: 'f', before: 'E', after: 'F', coalesceKey: 'other', time: 5000 });
  assert.equal(h.commitUndo()?.after, 'F');
  assert.equal(h.commitUndo()?.after, 'E');
  assert.equal(h.commitUndo()?.after, 'D');
  assert.equal(h.canUndo, false);
  assert.equal(h.commitRedo()?.after, 'D');
  h.push({ label: 'x', path: 'f', before: 'D', after: 'Z', time: 6000 });
  assert.equal(h.canRedo, false, 'a new edit clears redo');
});

test('framed JSON-RPC: noise tolerance, multi-byte bodies, errors', async () => {
  let sent = Buffer.alloc(0);
  const client = new FramedJsonRpcClient((data) => (sent = Buffer.concat([sent, data])));
  const reply = (obj: unknown) => {
    const body = Buffer.from(JSON.stringify(obj), 'utf8');
    return Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]);
  };
  const ok = client.request<{ text: string }>('echo', { text: 'ação' });
  const fail = client.request('fail');
  assert.match(sent.toString(), /"method":"echo"/);
  const both = Buffer.concat([
    Buffer.from('Building package executable...\n'),
    reply({ jsonrpc: '2.0', id: 1, result: { text: 'ação' } }),
    reply({ jsonrpc: '2.0', id: 2, error: { code: -32000, message: 'Nope', data: { code: 'nodeNotFound' } } }),
  ]);
  client.receive(both.subarray(0, 40));
  client.receive(both.subarray(40));
  assert.deepEqual(await ok, { text: 'ação' });
  await assert.rejects(fail, (e: unknown) => e instanceof RpcError && e.code === 'nodeNotFound');
});

test('VM service URIs normalize to WebSocket endpoints', () => {
  assert.equal(VmServiceClient.toWebSocketUri('http://127.0.0.1:1234/abc=/'), 'ws://127.0.0.1:1234/abc=/ws');
  assert.equal(VmServiceClient.toWebSocketUri('ws://127.0.0.1:1234/abc=/ws'), 'ws://127.0.0.1:1234/abc=/ws');
});

test('TS protocol mirrors the Dart runtime protocol', () => {
  const dart = fs.readFileSync(
    path.join(__dirname, '..', '..', '..', '..', 'flutter_designer_runtime', 'lib', 'src', 'protocol.dart'),
    'utf8',
  );
  assert.match(dart, new RegExp(`static const String version = '${PROTOCOL_VERSION.replace(/\./g, '\\.')}'`));
  for (const method of Object.values(Methods)) {
    assert.match(dart, new RegExp(`static const String \\w+ = '${method}';`), `method ${method} missing in Dart`);
  }
});

test('TS events mirror the Dart runtime events (componentError included)', () => {
  const dart = fs.readFileSync(
    path.join(__dirname, '..', '..', '..', '..', 'flutter_designer_runtime', 'lib', 'src', 'protocol.dart'),
    'utf8',
  );
  for (const event of Object.values(Events)) {
    assert.match(dart, new RegExp(`static const String \\w+ = '${event}';`), `event ${event} missing in Dart`);
  }
});

test('component designer: host failures, requirements, recents, declarations', () => {
  const base = {
    ok: false,
    component: 'FonteBadge',
    file: 'lib/a.dart',
    kind: 'component' as const,
    environment: 'material' as const,
    environments: ['auto' as const],
    scenario: 'Default',
    scenarios: [],
    requirements: [],
    path: '',
    relativePath: '',
    runtimeDependencyPresent: true,
    context: 'isolated' as const,
    environmentReason: 'requested',
    page: 'material' as const,
  };
  assert.deepEqual(parseMissing('fonte: Fonte'), { name: 'fonte', type: 'Fonte' });
  assert.deepEqual(parseMissing('onTap: void Function()'), { name: 'onTap', type: 'void Function()' });
  assert.equal(
    describeHostFailure({ ...base, reason: 'missingArguments', missing: ['fonte: Fonte', 'id: int'] }),
    'FonteBadge needs design-time values for: fonte, id.',
  );
  assert.match(describeHostFailure({ ...base, reason: 'invalidHost', problems: ['undefined_function: NaoExiste'] }), /does not compile: undefined_function: NaoExiste/);
  assert.equal(describeRequirements('X', []), undefined);
  assert.match(
    describeRequirements('CarrinhoBadge', [{ type: 'CartModel', via: 'context.watch<CartModel>()', package: 'provider' }])!,
    /^CarrinhoBadge requires: CartModel \(context\.watch<CartModel>\(\)\)\. .*wrappers/,
  );

  const items = [
    { id: 'a', name: 'Zeta' },
    { id: 'b', name: 'Alfa' },
    { id: 'c', name: 'Beta' },
  ];
  assert.deepEqual(orderByRecent(items, ['c', 'a']).map((i) => i.id), ['c', 'a', 'b']);
  assert.deepEqual(orderByRecent(items, []).map((i) => i.name), ['Alfa', 'Beta', 'Zeta']);
  assert.deepEqual(pushRecent(['a', 'b', 'c'], 'b', 3), ['b', 'a', 'c']);
  assert.deepEqual(pushRecent(['a', 'b', 'c'], 'd', 3), ['d', 'a', 'b']);

  const source = "import 'x';\n\n/// Doc.\nclass TestCard extends StatelessWidget {}\nabstract base class BaseCard {}\nclass TestCardState {}\n";
  assert.equal(declarationLine(source, 'TestCard'), 3);
  assert.equal(declarationLine(source, 'BaseCard'), 4);
  assert.equal(declarationLine(source, 'Nope'), undefined);
  assert.equal(isRunnable('screen'), true);
  assert.equal(isRunnable('infrastructure'), false);
});

test('DevTools pages: embedded URL, machine output, DTD of the workspace', () => {
  const url = new URL(
    devToolsPageUrl({ host: '127.0.0.1', port: 9100 }, { page: 'inspector', vmServiceUri: 'ws://127.0.0.1:5/abc=/ws', dtdUri: 'ws://127.0.0.1:7/x=', theme: 'dark' }),
  );
  assert.equal(url.pathname, '/inspector');
  assert.equal(url.searchParams.get('embedMode'), 'one');
  assert.equal(url.searchParams.get('ide'), 'VSCode');
  assert.equal(url.searchParams.get('uri'), 'ws://127.0.0.1:5/abc=/ws');
  assert.equal(url.searchParams.get('dtdUri'), 'ws://127.0.0.1:7/x=');
  assert.equal(url.searchParams.get('theme'), 'dark');

  assert.deepEqual(
    parseDevToolsStarted('Serving DevTools\n{"event":"server.started","method":"server.started","params":{"host":"127.0.0.1","port":62746,"pid":1,"protocolVersion":"1.2.0"}}\n'),
    { host: '127.0.0.1', port: 62746, protocolVersion: '1.2.0' },
  );
  assert.equal(parseDevToolsStarted('{"event":"other"}\nnot json'), undefined);

  const root = path.resolve('C:/work/app');
  const list = JSON.stringify([
    { wsUri: 'ws://old', workspaceRoot: path.resolve('C:/work'), epoch: 1 },
    { wsUri: 'ws://new', workspaceRoot: path.resolve('C:/work'), epoch: 5 },
    { wsUri: 'ws://other', workspaceRoot: path.resolve('C:/elsewhere'), epoch: 9 },
  ]);
  assert.equal(chooseDtd(list, root)?.wsUri, 'ws://new');
  assert.equal(chooseDtd(list, path.resolve('C:/nowhere')), undefined);
  assert.equal(chooseDtd('garbage', root), undefined);
});

test("DevTools server of the user's SDK starts and serves the embeddable Inspector page", async () => {
  const server = new DevToolsServer('dart', new ConsoleLogger('[devtools]', false));
  try {
    const info = await server.start();
    const response = await fetch(devToolsPageUrl(info, { page: 'inspector', theme: 'dark' }));
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('x-frame-options'), null, 'embeddable in an iframe');
    assert.match(await response.text(), /flutter_bootstrap|main\.dart/);
    assert.deepEqual(await server.start(), info, 'one server per window');
  } finally {
    server.dispose();
  }
});
