/**
 * Basic mode end to end: the app is started with its NORMAL entrypoint
 * (lib/main.dart, no designer runtime — like a plain F5) and the designer
 * works through the Flutter Inspector only.
 *
 * Usage: node out/test/e2e/basicMode.js [--no-impeller]
 */
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { CodeEngineProcess, resolveEngineLaunch } from '../../src/core/engine/codeEngine';
import { waitForEvent } from '../../src/core/events';
import { EditHistory } from '../../src/core/history/editHistory';
import { ConsoleLogger } from '../../src/core/logger';
import { ReloadCoordinator, VmServiceHotReloader } from '../../src/core/reload/hotReload';
import { InspectorRuntime } from '../../src/core/runtime/inspectorRuntime';
import { TreeNode } from '../../src/core/runtime/protocol';
import { DesignSession } from '../../src/core/session/designSession';
import { FileDocumentStore, ScriptedInteraction } from '../../src/core/session/ports';
import { VmServiceClient } from '../../src/core/vmService/vmServiceClient';

const repo = path.resolve(__dirname, '..', '..', '..', '..', '..');
const app = path.join(repo, 'examples', 'cadastro_app');
const screen = path.join(app, 'lib', 'screens', 'cadastro_cliente.dart');
const log = new ConsoleLogger('[basic]', process.argv.includes('--verbose'));
const extra = process.argv.includes('--no-impeller') ? ['--no-enable-impeller'] : [];

const flatten = (nodes: TreeNode[], out: TreeNode[] = []): TreeNode[] => {
  for (const n of nodes) {
    out.push(n);
    flatten(n.children, out);
  }
  return out;
};

async function startApp(attempt = 1): Promise<{ wsUri: string; stop: () => Promise<void> }> {
  const proc = spawn('flutter', ['run', '-d', 'windows', '--machine', ...extra, '-t', 'lib/main.dart'], { cwd: app, shell: true, stdio: ['pipe', 'pipe', 'pipe'] });
  let wsUri = '';
  let appId = '';
  let buffer = '';
  const transcript: string[] = [];
  try {
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('timeout')), 300000);
      proc.stdout!.on('data', (chunk: Buffer) => {
        buffer += chunk.toString();
        let nl: number;
        while ((nl = buffer.indexOf('\n')) >= 0) {
          const line = buffer.substring(0, nl).trim();
          buffer = buffer.substring(nl + 1);
          if (!line.startsWith('[{')) {
            if (line) transcript.push(line);
            continue;
          }
          for (const m of JSON.parse(line) as any[]) {
            if (m.event === 'app.debugPort') wsUri = m.params.wsUri;
            if (m.event === 'app.start') appId = m.params.appId;
            if (m.event === 'app.started') {
              clearTimeout(timer);
              resolve();
            }
            if (m.event === 'app.stop' && !wsUri) reject(new Error(transcript.slice(-10).join('\n')));
          }
        }
      });
      proc.stderr!.on('data', (c: Buffer) => transcript.push(c.toString()));
      proc.on('exit', (code) => reject(new Error(`exit ${code}`)));
    });
  } catch (error) {
    proc.kill();
    if (attempt < 3) {
      console.log(`  startup failed (attempt ${attempt}${String(error).includes('C1083') ? ', Windows build race' : ''}); retrying…`);
      return startApp(attempt + 1);
    }
    throw error;
  }
  return {
    wsUri,
    stop: async () => {
      proc.stdin!.write(JSON.stringify([{ id: 1, method: 'app.stop', params: { appId } }]) + '\n');
      await new Promise((r) => setTimeout(r, 3000));
      proc.kill();
    },
  };
}

async function main(): Promise<void> {
  const original = fs.readFileSync(screen, 'utf8');
  let stop: (() => Promise<void>) | undefined;
  let engine: CodeEngineProcess | undefined;
  try {
    console.log('▶ flutter run with the NORMAL entrypoint (no designer runtime)');
    engine = await CodeEngineProcess.start(
      resolveEngineLaunch({ configured: path.join(repo, 'packages', 'designer_code_engine'), extensionPath: path.join(repo, 'packages', 'vscode_extension'), dartExecutable: 'dart' }),
      app,
      undefined,
      log,
    );
    // Warm the analyzer while the app builds (the extension does this when
    // the palette loads): the first resolution of a Flutter file is slow.
    const warmed = engine.describeWidget(screen, undefined, { line: 1, column: 1 }).catch(() => undefined);
    const started = await startApp();
    await warmed;
    stop = started.stop;
    const vm = await VmServiceClient.connect(started.wsUri, log);
    const runtime = new InspectorRuntime(vm, log);
    if (!(await runtime.attach())) await runtime.waitUntilReady(30000);
    const hasDesigner = ((await vm.call<{ extensionRPCs?: string[] }>('getIsolate', { isolateId: runtime.currentIsolateId! })).extensionRPCs ?? []).some((r) =>
      r.startsWith('ext.flutter_designer.'),
    );
    assert.equal(hasDesigner, false, 'really a plain app');
    const reloader = new VmServiceHotReloader(vm, () => runtime.currentIsolateId, log);
    await reloader.init();
    const session = new DesignSession({
      runtime,
      engine,
      documents: new FileDocumentStore(),
      reload: new ReloadCoordinator(reloader, runtime.onReassembled, log, () => 0, 30000, () => runtime.capabilities.has('reassembleEvents')),
      history: new EditHistory(),
      ui: new ScriptedInteraction(),
      logger: log,
      projectRoot: app,
    });
    await session.start();
    const nodes = () => flatten(session.tree?.roots ?? []);
    console.log(`  summary tree: ${nodes().length} project widgets: ${[...new Set(nodes().map((n) => n.type))].join(', ')}`);
    assert.ok(nodes().some((n) => n.type === 'ElevatedButton'));

    console.log("▶ DESIGN = Flutter's own select mode");
    await session.setMode('design');
    assert.equal(session.mode, 'design');

    console.log('▶ select "Salvar" → source + typed properties');
    const salvar = nodes().find((n) => n.label === '"Salvar"')!;
    const selected = waitForEvent(session.onDidChangeSelection, (s) => s?.node.label === '"Salvar"' && !!s.description, 20000, 'selection');
    await session.select({ id: salvar.id });
    const sel = (await selected)!;
    console.log(`  ${sel.node.type} at ${path.basename(sel.path)}:${sel.node.location!.line} (${sel.description!.properties.length} properties)`);

    console.log('▶ edit Text.data → hot reload → UI updated');
    assert.equal((await session.setProperty('data', { kind: 'literal', value: 'Gravar' })).status, 'applied');
    await session.refreshTree();
    assert.ok(nodes().some((n) => n.label === '"Gravar"'), 'running app shows the edit');

    console.log('▶ live preview via the Inspector screenshot');
    const png = await session.previewSelection(200);
    assert.ok(png && Buffer.from(png, 'base64').subarray(1, 4).toString() === 'PNG');

    console.log('▶ undo → source restored');
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);
    await session.refreshTree();
    assert.ok(nodes().some((n) => n.label === '"Salvar"'));

    console.log('▶ designer-only features are refused clearly');
    await assert.rejects(session.setViewport({ width: 360, height: 800 }), /designer runtime/);
    await session.setMode('run');
    assert.equal(session.mode, 'run');
    console.log('\n✅ Basic mode (Flutter Inspector only) passed end to end.');
    session.dispose();
    runtime.dispose();
    vm.dispose();
  } finally {
    if (fs.readFileSync(screen, 'utf8') !== original) fs.writeFileSync(screen, original);
    await stop?.();
    await engine?.dispose();
  }
}

main().then(
  () => process.exit(0),
  (e) => {
    console.error('\n❌ Basic mode E2E failed:', e);
    process.exit(1);
  },
);
