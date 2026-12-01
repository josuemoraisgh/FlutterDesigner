/**
 * Official tools by composition (ADR 0013, phases 2–3), end to end on a real
 * app: the designer and the Flutter Inspector share one selection, and the
 * user's own DevTools serves the embeddable Inspector page for that app.
 *
 *   designer selects "Salvar" → VM `Inspect` event (what DevTools follows)
 *   and the Inspector's selected widget is that Text;
 *   the Inspector selects "Limpar" (setSelectionById, as DevTools does on a
 *   click) → the designer selects it with reason `inspector`, no echo;
 *   DevTools (user SDK) serves /inspector?uri=<app>&embedMode=one.
 *
 * Usage: node out/test/e2e/officialToolsFlow.js [--no-impeller] [--device windows]
 */
import assert from 'node:assert/strict';
import * as path from 'node:path';
import { CodeEngineProcess, resolveEngineLaunch } from '../../src/core/engine/codeEngine';
import { DevToolsServer, devToolsPageUrl } from '../../src/core/devtools/devtools';
import { waitForEvent } from '../../src/core/events';
import { EditHistory } from '../../src/core/history/editHistory';
import { ConsoleLogger } from '../../src/core/logger';
import { ReloadCoordinator, VmServiceHotReloader } from '../../src/core/reload/hotReload';
import { SelectionChangedEvent, TreeNode } from '../../src/core/runtime/protocol';
import { RuntimeClient } from '../../src/core/runtime/runtimeClient';
import { DesignSession } from '../../src/core/session/designSession';
import { FileDocumentStore, ScriptedInteraction } from '../../src/core/session/ports';
import { VmEvent, VmServiceClient } from '../../src/core/vmService/vmServiceClient';
import { flutterRun } from '../support/flutterRun';

const repo = path.resolve(__dirname, '..', '..', '..', '..', '..');
const app = path.join(repo, 'examples', 'cadastro_app');
const device = process.argv.includes('--device') ? process.argv[process.argv.indexOf('--device') + 1] : 'windows';
const log = new ConsoleLogger('[tools]', process.argv.includes('--verbose'));
const extra = process.argv.includes('--no-impeller') ? ['--no-enable-impeller'] : [];
const INSPECTOR = 'ext.flutter.inspector.';
const GROUP = 'e2e-devtools';

interface InspectorNode {
  valueId?: string;
  description?: string;
  textPreview?: string;
  createdByLocalProject?: boolean;
  creationLocation?: { file: string; line: number; column: number };
  children?: InspectorNode[];
}

const step = (title: string) => console.log(`\n▶ ${title}`);
const flatten = (nodes: TreeNode[], out: TreeNode[] = []): TreeNode[] => {
  for (const n of nodes) {
    out.push(n);
    flatten(n.children, out);
  }
  return out;
};

async function main(): Promise<void> {
  let stop: (() => Promise<void>) | undefined;
  let engine: CodeEngineProcess | undefined;
  const devTools = new DevToolsServer('dart', log);
  try {
    step('Start the app with the designer entrypoint');
    engine = await CodeEngineProcess.start(
      resolveEngineLaunch({ configured: path.join(repo, 'packages', 'designer_code_engine'), extensionPath: path.join(repo, 'packages', 'vscode_extension'), dartExecutable: 'dart' }),
      app,
      undefined,
      log,
    );
    const entry = await engine.generateEntrypoint('lib/main.dart');
    const started = await flutterRun({ cwd: app, target: entry.relativePath, device, extraArgs: extra, trace: (m) => log.trace(m) });
    stop = started.stop;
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
    const isolateId = runtime.currentIsolateId!;
    const inspector = async <T>(method: string, args: Record<string, string>): Promise<T> => {
      const r = await vm.call<{ result?: T }>(INSPECTOR + method, { isolateId, ...args });
      return (r.result ?? r) as T;
    };

    step('Designer → Inspector: selecting "Salvar" in the designer selects it in the Inspector');
    await vm.streamListen('Debug').catch(() => undefined);
    const announced: VmEvent[] = [];
    vm.onEvent('Debug')((e: VmEvent) => {
      if (e.kind === 'Inspect') announced.push(e);
    });
    // Inspector not shown: nothing is announced (debug consoles stay quiet).
    const limparNode = flatten(session.tree!.roots).find((n) => n.label === '"Limpar"')!;
    await session.select({ id: limparNode.id });
    await new Promise((r) => setTimeout(r, 1500));
    assert.equal(announced.length, 0, 'no Inspect events while the Inspector is not shown');
    // The IDE shows the Inspector: announcements on.
    await runtime.setInspectorSync(true);
    const inspected = waitForEvent(vm.onEvent('Debug'), (e: VmEvent) => e.kind === 'Inspect', 20000, 'Inspect event');
    const salvar = flatten(session.tree!.roots).find((n) => n.label === '"Salvar"')!;
    await session.select({ id: salvar.id });
    const event = await inspected;
    console.log(`  VM Inspect event: ${(event.inspectee as { classRef?: { name?: string } } | undefined)?.classRef?.name ?? '?'}`);
    const selectedInInspector = await inspector<InspectorNode>('getSelectedSummaryWidget', { objectGroup: GROUP, previousSelectionId: '' });
    const at = (n: InspectorNode) => `${path.basename(n.creationLocation?.file ?? '?')}:${n.creationLocation?.line}:${n.creationLocation?.column}`;
    assert.equal(at(selectedInInspector), `${path.basename(salvar.location!.file)}:${salvar.location!.line}:${salvar.location!.column}`, 'the Inspector selected the same widget');
    console.log(`  Inspector selection: ${selectedInInspector.description} at ${at(selectedInInspector)}`);

    step('Inspector → designer: a click on "Limpar" in the Inspector (setSelectionById) selects it in the designer');
    const root = await inspector<InspectorNode>('getRootWidgetTree', { groupName: GROUP, isSummaryTree: 'true', withPreviews: 'true', fullDetails: 'false' });
    const all: InspectorNode[] = [];
    const walk = (n: InspectorNode) => {
      all.push(n);
      (n.children ?? []).forEach(walk);
    };
    walk(root);
    const limpar = all.find((n) => n.textPreview === 'Limpar' && n.valueId);
    assert.ok(limpar, 'Limpar is in the Inspector tree');
    const designerSelection = waitForEvent(runtime.onSelectionChanged, (e: SelectionChangedEvent) => e.reason === 'inspector', 20000, 'inspector selection');
    await inspector('setSelectionById', { arg: limpar!.valueId!, objectGroup: GROUP });
    const selected = await designerSelection;
    assert.equal(selected.node?.type, 'Text');
    assert.ok(selected.node?.location?.file.endsWith('cadastro_cliente.dart'), 'mapped to the source');
    await new Promise((r) => setTimeout(r, 300));
    assert.equal(session.selection?.node.label, '"Limpar"', 'the IDE follows');
    const stillInInspector = await inspector<InspectorNode>('getSelectedSummaryWidget', { objectGroup: GROUP, previousSelectionId: '' });
    const loc = selected.node!.location!;
    assert.equal(at(stillInInspector), `${path.basename(loc.file)}:${loc.line}:${loc.column}`, 'no echo back: the Inspector keeps its selection');

    step("The user's DevTools serves the embeddable Inspector for this app");
    const info = await devTools.start();
    const url = devToolsPageUrl(info, { page: 'inspector', vmServiceUri: started.wsUri, theme: 'dark' });
    const page = await fetch(url);
    assert.equal(page.status, 200);
    assert.equal(page.headers.get('x-frame-options'), null);
    console.log(`  ${url.replace(/uri=[^&]+/, 'uri=…')}`);

    console.log('\n✅ Official tools (Inspector by composition) passed end to end.');
    session.dispose();
    runtime.dispose();
    vm.dispose();
  } finally {
    devTools.dispose();
    await stop?.();
    await engine?.dispose();
  }
}

main().then(
  () => process.exit(0),
  (e) => {
    console.error('\n❌ Official tools E2E failed:', e);
    process.exit(1);
  },
);
