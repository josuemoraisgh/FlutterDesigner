/**
 * Acceptance criterion §62 (Component Runner), end to end on a real app:
 *
 *   lib/widgets/test_card.dart → engine generates the Component Session host
 *   (.dart_tool only) → flutter run of THAT host (not the app) → handshake
 *   says "component TestCard" → DESIGN → select Text('Teste') → edit to
 *   'Novo teste' → the ORIGINAL file changes → hot reload → the running
 *   component shows it → a build error becomes a readable panel and a
 *   componentError event → fixed by reload → RUN.
 *
 * Usage: node out/test/e2e/componentFlow.js [--no-impeller] [--device windows]
 */
import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { CodeEngineProcess, resolveEngineLaunch } from '../../src/core/engine/codeEngine';
import { waitForEvent } from '../../src/core/events';
import { EditHistory } from '../../src/core/history/editHistory';
import { ConsoleLogger } from '../../src/core/logger';
import { ReloadCoordinator, VmServiceHotReloader } from '../../src/core/reload/hotReload';
import { TreeNode } from '../../src/core/runtime/protocol';
import { RuntimeClient } from '../../src/core/runtime/runtimeClient';
import { DesignSession } from '../../src/core/session/designSession';
import { FileDocumentStore, ScriptedInteraction } from '../../src/core/session/ports';
import { VmServiceClient } from '../../src/core/vmService/vmServiceClient';
import { flutterRun } from '../support/flutterRun';

const repo = path.resolve(__dirname, '..', '..', '..', '..', '..');
const app = path.join(repo, 'examples', 'cadastro_app');
const card = path.join(app, 'lib', 'widgets', 'test_card.dart');
const device = process.argv.includes('--device') ? process.argv[process.argv.indexOf('--device') + 1] : 'windows';
const log = new ConsoleLogger('[component]', process.argv.includes('--verbose'));
const extra = process.argv.includes('--no-impeller') ? ['--no-enable-impeller'] : [];

const step = (title: string) => console.log(`\n▶ ${title}`);
const flatten = (nodes: TreeNode[], out: TreeNode[] = []): TreeNode[] => {
  for (const n of nodes) {
    out.push(n);
    flatten(n.children, out);
  }
  return out;
};

const startHost = (target: string) => flutterRun({ cwd: app, target, device, extraArgs: extra, trace: (m) => log.trace(m) });

async function main(): Promise<void> {
  const original = fs.readFileSync(card, 'utf8');
  const mainDart = path.join(app, 'lib', 'main.dart');
  const mainOriginal = fs.readFileSync(mainDart, 'utf8');
  let stop: (() => Promise<void>) | undefined;
  let engine: CodeEngineProcess | undefined;
  try {
    step('Engine: component index and the Component Session host for TestCard');
    engine = await CodeEngineProcess.start(
      resolveEngineLaunch({ configured: path.join(repo, 'packages', 'designer_code_engine'), extensionPath: path.join(repo, 'packages', 'vscode_extension'), dartExecutable: 'dart' }),
      app,
      undefined,
      log,
    );
    const index = await engine.components({ file: card });
    assert.deepEqual(index.map((c) => [c.name, c.kind, c.previewable]), [['TestCard', 'component', true]]);
    const libBefore = fs.readdirSync(path.join(app, 'lib'), { recursive: true }).length;
    const host = await engine.componentHost({ file: card, name: 'TestCard' });
    assert.equal(host.ok, true, JSON.stringify(host));
    assert.equal(host.environment, 'material');
    assert.equal(host.relativePath, '.dart_tool/flutter_designer/component_main.dart');
    assert.ok(fs.readFileSync(host.path, 'utf8').includes("component: 'TestCard'"));
    assert.equal(fs.readdirSync(path.join(app, 'lib'), { recursive: true }).length, libBefore, 'nothing written to lib/ (§13)');
    console.log(`  host ${host.relativePath} (${host.environment}), ${host.previews?.count ?? 0} palette previews`);

    step(`flutter run -d ${device} -t ${host.relativePath} (the component, not the app)`);
    const t0 = Date.now();
    const started = await startHost(host.relativePath);
    stop = started.stop;
    console.log(`  component running in ${((Date.now() - t0) / 1000).toFixed(1)}s`);

    const vm = await VmServiceClient.connect(started.wsUri, log);
    const runtime = new RuntimeClient(vm, log);
    if (!(await runtime.attach())) await runtime.waitUntilReady(30000);
    const reloader = new VmServiceHotReloader(vm, () => runtime.currentIsolateId, log);
    await reloader.init();
    const session = new DesignSession({
      runtime,
      engine,
      documents: new FileDocumentStore(),
      reload: new ReloadCoordinator(reloader, runtime.onReassembled, log, () => 0),
      history: new EditHistory(),
      ui: new ScriptedInteraction(),
      logger: log,
      projectRoot: app,
    });
    await session.start();

    step('The session is a Component Session hosting only TestCard (§15)');
    assert.deepEqual(session.info, { kind: 'component', component: 'TestCard', context: 'isolated' });
    const nodes = () => flatten(session.tree?.roots ?? []);
    const types = [...new Set(nodes().map((n) => n.type))];
    console.log(`  design tree: ${types.join(', ')}`);
    assert.ok(nodes().some((n) => n.type === 'Text' && n.label === '"Teste"'), 'TestCard content is designable');
    assert.ok(!types.includes('ElevatedButton') && !types.includes('TextFormField'), "the app's screens are not running");
    assert.ok(!types.includes('MaterialApp') && !types.includes('DesignerComponentHost'), 'the host (in .dart_tool) is not a design node');

    step("DESIGN → select Text('Teste') → edit to 'Novo teste'");
    await session.setMode('design');
    assert.equal(session.mode, 'design');
    const text = nodes().find((n) => n.type === 'Text' && n.label === '"Teste"')!;
    const selected = waitForEvent(session.onDidChangeSelection, (s) => s?.node.label === '"Teste"' && !!s.description, 20000, 'selection');
    await session.select({ id: text.id });
    const selection = (await selected)!;
    assert.equal(path.normalize(selection.path), path.normalize(card), 'the selection points to the ORIGINAL file');
    assert.equal((await session.setProperty('data', { kind: 'literal', value: 'Novo teste' })).status, 'applied');

    step('The original file changed; hot reload shows it in the running component');
    const edited = fs.readFileSync(card, 'utf8');
    assert.ok(edited.includes("Text('Novo teste')"), edited);
    assert.equal(fs.readFileSync(mainDart, 'utf8'), mainOriginal, 'only the component file changed');
    await session.refreshTree();
    assert.ok(nodes().some((n) => n.label === '"Novo teste"'), 'running component shows the edit');
    const png = await session.previewSelection(200);
    assert.ok(png && Buffer.from(png, 'base64').subarray(1, 4).toString() === 'PNG', 'live preview of the edited widget');

    step('A build error becomes a readable panel + componentError event (§36/§37)');
    const failure = waitForEvent(runtime.onComponentError, (e) => e.component === 'TestCard', 30000, 'componentError');
    fs.writeFileSync(card, edited.replace("child: Text('Novo teste'),", "child: Text((null as String?)!),"));
    await engine.filesChanged([card]);
    await reloader.reload();
    const error = await failure;
    console.log(`  componentError: ${error.message.split('\n')[0]}`);
    assert.match(error.message, /Null check operator/);
    assert.ok(error.stack && error.stack.split('\n').length <= 40);

    step('Fix the file → hot reload → the component renders again');
    fs.writeFileSync(card, edited);
    await engine.filesChanged([card]);
    await reloader.reload();
    await new Promise((r) => setTimeout(r, 500));
    await session.refreshTree();
    assert.ok(nodes().some((n) => n.label === '"Novo teste"'), 'component back after the fix');

    step('RUN');
    await session.setMode('run');
    assert.equal(session.mode, 'run');
    console.log('  ✔ isolated Component Session (§62)');
    session.dispose();
    runtime.dispose();
    vm.dispose();
    await stop();
    stop = undefined;

    await applicationContext(engine);
    console.log('\n✅ Component Runner (§62) and Application Context (§28) passed end to end.');
  } finally {
    fs.writeFileSync(card, original);
    if (fs.readFileSync(empresaCard, 'utf8') !== empresaOriginal) fs.writeFileSync(empresaCard, empresaOriginal);
    await stop?.();
    await engine?.dispose();
  }
}

const empresaCard = path.join(app, 'lib', 'widgets', 'empresa_card.dart');
const empresaOriginal = fs.readFileSync(empresaCard, 'utf8');

/**
 * §28: EmpresaCard reads AppInfo, which only the app provides (above its
 * MaterialApp). The engine deduces that and hosts it in the app's own
 * context: the app's main() runs and the card is pushed over its navigator.
 */
async function applicationContext(engine: CodeEngineProcess): Promise<void> {
  step('Application Context: EmpresaCard reads AppInfo → the host runs the app’s own main()');
  const host = await engine.componentHost({ file: empresaCard, name: 'EmpresaCard' });
  assert.equal(host.ok, true, JSON.stringify(host));
  assert.equal(host.environment, 'app');
  assert.equal(host.context, 'application');
  assert.deepEqual(host.requirements, [{ type: 'AppInfo', via: 'AppInfo.of(context)', package: 'cadastro_app' }]);
  console.log(`  ${host.environmentReason}`);

  const started = await startHost(host.relativePath);
  try {
    const vm = await VmServiceClient.connect(started.wsUri, log);
    const runtime = new RuntimeClient(vm, log);
    if (!(await runtime.attach())) await runtime.waitUntilReady(30000);
    const reloader = new VmServiceHotReloader(vm, () => runtime.currentIsolateId, log);
    await reloader.init();
    const session = new DesignSession({
      runtime,
      engine,
      documents: new FileDocumentStore(),
      reload: new ReloadCoordinator(reloader, runtime.onReassembled, log, () => 0),
      history: new EditHistory(),
      ui: new ScriptedInteraction(),
      logger: log,
      projectRoot: app,
    });
    await session.start();
    assert.deepEqual(session.info, { kind: 'component', component: 'EmpresaCard', context: 'application' });

    // The page is pushed once the app has built its navigator; the tree then focuses on it.
    const nodes = () => flatten(session.tree?.roots ?? []);
    const deadline = Date.now() + 30000;
    while (!nodes().some((n) => n.label === '"ACME Cadastros"') && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 300));
      await session.refreshTree();
    }
    const types = [...new Set(nodes().map((n) => n.type))];
    console.log(`  design tree: ${types.join(', ')}`);
    assert.ok(nodes().some((n) => n.label === '"ACME Cadastros"'), 'the card sees what the app provides');
    assert.ok(!types.includes('ElevatedButton') && !types.includes('AppInfo'), 'only the component page is designed');

    step("DESIGN → edit Text('Empresa') → the original file changes → hot reload");
    await session.setMode('design');
    const label = nodes().find((n) => n.label === '"Empresa"')!;
    const selected = waitForEvent(session.onDidChangeSelection, (s) => s?.node.label === '"Empresa"' && !!s.description, 20000, 'selection');
    await session.select({ id: label.id });
    assert.equal(path.normalize((await selected)!.path), path.normalize(empresaCard));
    assert.equal((await session.setProperty('data', { kind: 'literal', value: 'Empresa atual' })).status, 'applied');
    assert.ok(fs.readFileSync(empresaCard, 'utf8').includes("Text('Empresa atual')"));
    await session.refreshTree();
    assert.ok(nodes().some((n) => n.label === '"Empresa atual"'), 'reloaded inside the app context');
    assert.ok(nodes().some((n) => n.label === '"ACME Cadastros"'), 'still in the app context after reload');
    await session.setMode('run');
    console.log('  ✔ Application Context');
    session.dispose();
    runtime.dispose();
    vm.dispose();
  } finally {
    fs.writeFileSync(empresaCard, empresaOriginal);
    await started.stop();
  }
}

main().then(
  () => process.exit(0),
  (e) => {
    console.error('\n❌ Component Runner E2E failed:', e);
    process.exit(1);
  },
);
