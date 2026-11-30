/**
 * End-to-end acceptance test of the first milestone (no mocks):
 *
 *   flutter run (debug, designer entrypoint) → VM service → runtime handshake
 *   → DESIGN mode → click a real widget → source location → AST description
 *   → edit property → Dart file changes → hot reload → UI changed → undo →
 *   insert (drop) → delete → RUN mode → the widget works normally.
 *
 * Usage: node out/test/e2e/mvpFlow.js [--device windows]
 */
import assert from 'node:assert/strict';
import { ChildProcess, spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { FileSnapshotSink, SessionBridge } from '../../src/core/agents/sessionBridge';
import { CodeEngineProcess, resolveAgentServerLaunch, resolveEngineLaunch } from '../../src/core/engine/codeEngine';
import { waitForEvent } from '../../src/core/events';
import { EditHistory } from '../../src/core/history/editHistory';
import { ConsoleLogger } from '../../src/core/logger';
import { ReloadCoordinator, VmServiceHotReloader } from '../../src/core/reload/hotReload';
import { NodeDetails, TreeNode } from '../../src/core/runtime/protocol';
import { RuntimeClient } from '../../src/core/runtime/runtimeClient';
import { DesignSession } from '../../src/core/session/designSession';
import { FileDocumentStore, ScriptedInteraction } from '../../src/core/session/ports';
import { VmServiceClient } from '../../src/core/vmService/vmServiceClient';
import { McpClient } from '../support/mcpClient';

const repo = path.resolve(__dirname, '..', '..', '..', '..', '..');
const app = path.join(repo, 'examples', 'cadastro_app');
const screen = path.join(app, 'lib', 'screens', 'cadastro_cliente.dart');
const device = process.argv.includes('--device') ? process.argv[process.argv.indexOf('--device') + 1] : 'windows';
const log = new ConsoleLogger('[e2e]', process.argv.includes('--verbose'));
// Machines without a D3D11 device (e.g. some RDP sessions) need Skia's
// software fallback: Impeller has none.
const extraFlutterArgs = process.argv.includes('--no-impeller') ? ['--no-enable-impeller'] : [];

function step(title: string): void {
  console.log(`\n▶ ${title}`);
}

function flatten(nodes: TreeNode[], out: TreeNode[] = []): TreeNode[] {
  for (const n of nodes) {
    out.push(n);
    flatten(n.children, out);
  }
  return out;
}

async function startApp(attempt = 1): Promise<{ proc: ChildProcess; wsUri: string; appId: string; stop: () => Promise<void> }> {
  const proc = spawn('flutter', ['run', '-d', device, '--machine', ...extraFlutterArgs, '-t', '.dart_tool/flutter_designer/designer_main.dart'], {
    cwd: app,
    shell: true,
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  let wsUri = '';
  let appId = '';
  let buffer = '';
  const transcript: string[] = [];
  const started = new Promise<void>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('flutter run did not start in time')), 300000);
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
        for (const message of JSON.parse(line) as any[]) {
          if (message.event === 'app.debugPort') wsUri = message.params.wsUri;
          if (message.event === 'app.start') appId = message.params.appId;
          if (message.event === 'app.progress' && message.params.message) log.trace(message.params.message);
          if (message.event === 'app.started') {
            clearTimeout(timer);
            resolve();
          }
          if (message.event === 'app.stop' && !wsUri) {
            reject(new Error(`App stopped during startup:\n${transcript.slice(-25).join('\n')}`));
          }
        }
      }
    });
    proc.stderr!.on('data', (c: Buffer) => transcript.push(c.toString().trim()));
    proc.on('exit', (code) => reject(new Error(`flutter run exited (${code})`)));
  });
  try {
    await started;
  } catch (error) {
    proc.kill();
    // Flutter 3.50 Windows: when the build hash changes, `unpack_windows`
    // can race MSBuild's parallel compile of cpp_client_wrapper (C1083).
    // The next attempt finds the unpack stamp current and builds cleanly.
    if (String(error).includes('C1083') && attempt < 3) {
      console.log(`  native build race (C1083) on attempt ${attempt}; retrying…`);
      return startApp(attempt + 1);
    }
    throw error;
  }
  const stop = async () => {
    try {
      proc.stdin!.write(JSON.stringify([{ id: 1, method: 'app.stop', params: { appId } }]) + '\n');
      await new Promise((r) => setTimeout(r, 3000));
    } finally {
      proc.kill();
    }
  };
  return { proc, wsUri, appId, stop };
}

async function main(): Promise<void> {
  const original = fs.readFileSync(screen, 'utf8');
  let stopApp: (() => Promise<void>) | undefined;
  let engine: CodeEngineProcess | undefined;
  const ui = new ScriptedInteraction({ pick: (_m, options) => options[0]?.id });

  try {
    step('Start code engine and generate the designer entrypoint');
    const launch = resolveEngineLaunch({
      configured: path.join(repo, 'packages', 'designer_code_engine'),
      extensionPath: path.join(repo, 'packages', 'vscode_extension'),
      dartExecutable: 'dart',
    });
    engine = await CodeEngineProcess.start(launch, app, undefined, log);
    const entry = await engine.generateEntrypoint('lib/main.dart');
    assert.ok(fs.existsSync(entry.path), 'entrypoint generated');
    assert.equal(entry.runtimeDependencyPresent, true);

    step(`flutter run -d ${device} (debug) with the designer entrypoint`);
    const t0 = Date.now();
    const started = await startApp();
    stopApp = started.stop;
    console.log(`  app started in ${((Date.now() - t0) / 1000).toFixed(1)}s, VM service ${started.wsUri.replace(/\/[^/]+=\//, '/…/')}`);

    step('Connect VS Code side to the runtime (VM service + handshake)');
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
      ui,
      logger: log,
      projectRoot: app,
    });
    await session.start();
    const tree = flatten(session.tree!.roots);
    console.log(`  design tree: ${tree.length} project widgets: ${[...new Set(tree.map((n) => n.type))].join(', ')}`);
    assert.ok(tree.some((n) => n.type === 'ElevatedButton'), 'tree contains the ElevatedButton');
    assert.ok(!tree.some((n) => n.type === 'InkWell'), 'framework internals are hidden');

    const findNode = (type: string, label?: string) =>
      flatten(session.tree!.roots).find((n) => n.type === type && (label === undefined || n.label === label));
    const details = (n: TreeNode) => runtime.getNode({ id: n.id });

    step('Enter DESIGN mode and click the real ElevatedButton');
    await session.setMode('design');
    assert.equal(session.mode, 'design');
    const button = await details(findNode('ElevatedButton')!);
    const [bx, by, bw, bh] = button.rect!;
    const selected = waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'ElevatedButton' && !!s.description, 30000, 'selection');
    await runtime.simulatePointer('tap', bx + 4, by + bh - 4);
    const selection = (await selected)!;
    const sourceLine = original.split('\n').findIndex((l) => l.includes('ElevatedButton(')) + 1;
    console.log(`  selected ${selection.node.type} at ${path.basename(selection.path)}:${selection.node.location!.line}:${selection.node.location!.column}`);
    assert.equal(selection.path.toLowerCase(), screen.toLowerCase());
    assert.equal(selection.node.location!.line, sourceLine, 'source line identified');
    const desc = selection.description!;
    assert.equal(desc.node.className, 'ElevatedButton');
    const onPressed = desc.events.find((e) => e.name === 'onPressed')!;
    assert.equal(onPressed.value?.kind, 'methodRef');
    console.log(`  properties: ${desc.properties.length}, events: ${desc.events.map((e) => e.name).join(', ')}, slots: ${desc.slots.map((s) => s.name).join(', ')}`);
    assert.ok(findNode('Text', '"Clientes salvos: 0"'), 'design-mode click did NOT run onPressed');

    step('Edit a property of a real widget: Padding.padding 16 → 32 (layout changes)');
    const textFieldBefore = (await details(findNode('TextField')!)).rect!;
    await session.select({ id: findNode('Padding')!.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'Padding' && !!s.description, 15000, 'padding selection');
    const paddingProp = session.selection!.description!.properties.find((p) => p.name === 'padding')!;
    assert.equal(paddingProp.value?.kind, 'edgeInsets');
    const tEdit = Date.now();
    const outcome = await session.setProperty('padding', { kind: 'edgeInsets', mode: 'all', left: 32, top: 32, right: 32, bottom: 32 });
    assert.equal(outcome.status, 'applied', JSON.stringify(outcome));
    const afterPadding = fs.readFileSync(screen, 'utf8');
    assert.ok(afterPadding.includes('padding: const EdgeInsets.all(32),'), 'Dart source changed exactly');
    assert.equal(afterPadding.replace('EdgeInsets.all(32)', 'EdgeInsets.all(16)'), original, 'nothing else changed');
    await session.refreshTree();
    const textFieldAfter = (await details(findNode('TextField')!)).rect!;
    console.log(`  edit+validate+save+reload in ${Date.now() - tEdit}ms; TextField x: ${textFieldBefore[0]} → ${textFieldAfter[0]}`);
    assert.equal(textFieldAfter[0] - textFieldBefore[0], 16, 'running app reflects the new padding');
    assert.equal(session.selection?.node.type, 'Padding', 'selection survived hot reload');

    step('Edit a Text literal: Salvar → Gravar');
    await session.select({ id: findNode('Text', '"Salvar"')!.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.label === '"Salvar"' && !!s.description, 15000, 'text selection');
    assert.equal((await session.setProperty('data', { kind: 'literal', value: 'Gravar' })).status, 'applied');
    await session.refreshTree();
    assert.ok(findNode('Text', '"Gravar"'), 'UI shows the new text');
    assert.ok(fs.readFileSync(screen, 'utf8').includes("child: const Text('Gravar')"));

    step('Undo twice → source and UI restored');
    assert.equal(await session.undo(), true);
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original, 'file byte-identical to the original');
    await session.refreshTree();
    assert.ok(findNode('Text', '"Salvar"'));
    assert.equal((await details(findNode('TextField')!)).rect![0], textFieldBefore[0]);

    step('Insert a widget by placing it in the app (palette → click between fields)');
    const email = (await details(flatten(session.tree!.roots).filter((n) => n.type === 'TextField')[1])).rect!;
    await session.beginPlacement('sdk:TextField', 'TextField');
    const edited = waitForEvent(session.onDidEdit, () => true, 60000, 'insert edit');
    await runtime.simulatePointer('tap', email[0] + email[2] / 2, email[1] + 2);
    console.log(`  ${(await edited).label}`);
    await session.refreshTree();
    const fields = flatten(session.tree!.roots).filter((n) => n.type === 'TextField');
    assert.equal(fields.length, 3, 'new TextField rendered by Flutter');
    const withInsert = fs.readFileSync(screen, 'utf8');
    assert.ok(withInsert.includes("const TextField(decoration: InputDecoration(labelText: 'Label')),"));

    step('Delete the inserted widget');
    const inserted = fields.find((n) => n.location!.line === withInsert.split('\n').findIndex((l) => l.includes("labelText: 'Label'")) + 1)!;
    await session.select({ id: inserted.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === inserted.id && !!s.description, 15000, 'inserted selection');
    assert.equal((await session.deleteSelected()).status, 'applied');
    await session.refreshTree();
    assert.equal(flatten(session.tree!.roots).filter((n) => n.type === 'TextField').length, 2);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);

    step('Phase 2: nested property (Text.style.fontSize) through TextStyle creation');
    const salvar = findNode('Text', '"Salvar"')!;
    const salvarBefore = (await details(salvar)).rect!;
    await session.select({ id: salvar.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === salvar.id && !!s.description, 15000, 'text selection');
    const style = session.selection!.description!.properties.find((p) => p.name === 'style')!;
    assert.equal(style.editor, 'object');
    assert.equal(style.objectType, 'TextStyle');
    assert.equal((await session.setProperty('fontSize', { kind: 'literal', value: 28 }, { path: ['style'] })).status, 'applied');
    assert.ok(fs.readFileSync(screen, 'utf8').includes('style: TextStyle(fontSize: 28)'), 'TextStyle created in source');
    await session.refreshTree();
    const salvarAfter = (await details(findNode('Text', '"Salvar"')!)).rect!;
    console.log(`  "Salvar" height ${salvarBefore[3].toFixed(1)} → ${salvarAfter[3].toFixed(1)}`);
    assert.ok(salvarAfter[3] > salvarBefore[3] + 5, 'bigger font rendered');

    step('Phase 2: live preview rendered by Flutter');
    const png = await session.previewSelection(200);
    assert.ok(png && Buffer.from(png, 'base64').subarray(1, 4).toString() === 'PNG', 'PNG screenshot of the selection');
    console.log(`  preview: ${Math.round((png.length * 3) / 4 / 1024)} KB PNG`);
    if (process.env.FD_SAVE_PREVIEW) fs.writeFileSync(process.env.FD_SAVE_PREVIEW, Buffer.from(png, 'base64'));

    step('Phase 2: extract the "Limpar" closure into a handler method');
    const limpar = findNode('TextButton')!;
    await session.select({ id: limpar.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === limpar.id && !!s.description, 15000, 'button selection');
    assert.equal(session.selection!.description!.events.find((e) => e.name === 'onPressed')!.value?.kind, 'closure');
    assert.equal((await session.createEventHandler('onPressed')).status, 'applied');
    const withHandler = fs.readFileSync(screen, 'utf8');
    assert.ok(withHandler.includes('onPressed: _onLimparPressed'), 'event points to the new method');
    assert.ok(/void _onLimparPressed\(\) \{\s*nomeController\.clear\(\);\s*\}/.test(withHandler), 'closure body moved into the method');
    await session.refreshSelection();
    assert.equal(session.selection!.description!.events.find((e) => e.name === 'onPressed')!.value?.kind, 'methodRef');

    step('Phase 2: undo both edits → source restored');
    assert.equal(await session.undo(), true);
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);

    step('Phase 2: palette previews rendered offscreen by the app (with its theme)');
    for (const id of ['sdk:ElevatedButton', 'sdk:TextField', 'sdk:Chip', 'sdk:Card']) {
      const shot = await runtime.renderPreview(id, 200);
      assert.ok(shot.png && Buffer.from(shot.png, 'base64').subarray(1, 4).toString() === 'PNG', `${id} preview`);
      if (process.env.FD_SAVE_PREVIEW && id === 'sdk:TextField') {
        fs.writeFileSync(process.env.FD_SAVE_PREVIEW.replace(/\.png$/, '-palette.png'), Buffer.from(shot.png, 'base64'));
      }
      console.log(`  ${id}: ${shot.logicalSize?.map((v) => Math.round(v)).join('×')} px`);
    }
    await session.refreshTree();
    assert.ok(!flatten(session.tree!.roots).some((n) => n.type === 'Card'), 'previews never enter the design tree');

    step('Phase 2: copy a widget and paste it as a sibling in another list (imports carried)');
    const spacer = flatten(session.tree!.roots).find((n) => n.type === 'SizedBox')!;
    await session.select({ id: spacer.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === spacer.id && !!s.description, 15000, 'sizedbox selection');
    const copied = await session.copySelected();
    assert.equal(copied.source, 'const SizedBox(height: 12)');
    const textButton = findNode('TextButton')!;
    await session.select({ id: textButton.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === textButton.id && !!s.description, 15000, 'button selection');
    assert.equal((await session.pasteIntoSelection()).status, 'applied');
    const pasted = fs.readFileSync(screen, 'utf8');
    assert.ok(/child: const Text\('Limpar'\),\s*\),\s*const SizedBox\(height: 12\),/.test(pasted), 'pasted right after the TextButton');
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);

    step('Phase 3: emulate a phone viewport (dark, text ×1.3) on the live app');
    const fieldBefore = (await details(findNode('TextField')!)).size!;
    await session.setViewport({ width: 360, height: 800, brightness: 'dark', textScale: 1.3 });
    const fieldPhone = (await details(findNode('TextField')!)).size!;
    console.log(`  TextField logical width ${fieldBefore[0]} → ${fieldPhone[0]} (360 − 2×16 padding)`);
    assert.equal(fieldPhone[0], 328);
    const scaledButton = (await details(findNode('ElevatedButton')!)).rect!;
    const viaPointer = waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'ElevatedButton', 15000, 'scaled selection');
    await runtime.simulatePointer('tap', scaledButton[0] + 3, scaledButton[1] + scaledButton[3] - 3);
    await viaPointer;
    console.log('  selection under the scaled viewport ✔');
    await session.setViewport(null);
    assert.equal((await details(findNode('TextField')!)).size![0], fieldBefore[0], 'real window restored');

    step('Phase 3: theme inspector reads the live ThemeData');
    const theme = await runtime.getTheme();
    assert.ok(theme && theme.useMaterial3 === true && typeof theme.colorScheme.primary === 'number', 'theme snapshot');
    console.log(`  Material 3, primary ${(theme.colorScheme.primary >>> 0).toString(16)}, bodyMedium ${theme.textTheme.bodyMedium.size}px`);

    step('Phase 3: multi-selection edits two widgets in one transaction');
    const boxes = flatten(session.tree!.roots).filter((n) => n.type === 'SizedBox');
    await session.select({ id: boxes[0].id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === boxes[0].id && !!s.description, 15000, 'primary');
    const multi = waitForEvent(session.onDidChangeSelection, (s) => (s?.additional.length ?? 0) === 1 && !!s?.common, 15000, 'multi');
    await session.toggleInSelection({ id: boxes[1].id });
    const multiState = (await multi)!;
    assert.ok(multiState.common!.includes('height'), 'shared property');
    assert.equal((await session.setProperty('height', { kind: 'literal', value: 20 })).status, 'applied');
    const multiEdited = fs.readFileSync(screen, 'utf8');
    assert.equal((multiEdited.match(/SizedBox\(height: 20\)/g) ?? []).length, 2, 'both widgets edited');
    assert.equal(await session.undo(), true, 'one undo step');
    assert.equal(fs.readFileSync(screen, 'utf8'), original);

    step('Phase 3: event action "Show SnackBar" (replacing the handler after confirmation)');
    await session.select({ id: findNode('ElevatedButton')!.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'ElevatedButton' && (s?.additional.length ?? 0) === 0 && !!s.description, 15000, 'button');
    assert.equal((await session.setEventAction('onPressed', { kind: 'snackbar', message: 'Salvo!' })).status, 'applied');
    const compact = fs.readFileSync(screen, 'utf8').replace(/\s+/g, '').replace(/,\)/g, ')');
    assert.ok(
      compact.includes("onPressed:()=>ScaffoldMessenger.of(context).showSnackBar(constSnackBar(content:Text('Salvo!')))"),
      'idiomatic SnackBar code',
    );
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);

    step('Phase 3: convert the buttons Row into a Column (layout changes, arguments kept)');
    const row = findNode('Row')!;
    const salvarRowRect = (await details(findNode('ElevatedButton')!)).rect!;
    const limparRowRect = (await details(findNode('TextButton')!)).rect!;
    await session.select({ id: row.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === row.id && !!s.description, 15000, 'row');
    assert.deepEqual(session.selection!.description!.node.conversions, ['Column']);
    assert.equal((await session.convertSelected('Column')).status, 'applied');
    assert.ok(fs.readFileSync(screen, 'utf8').includes('child: Column(\n') || /Column\(\s*mainAxisAlignment: MainAxisAlignment\.end/.test(fs.readFileSync(screen, 'utf8')));
    await session.refreshTree();
    const salvarColRect = (await details(findNode('ElevatedButton')!)).rect!;
    console.log(`  Salvar: (${Math.round(salvarRowRect[0])},${Math.round(salvarRowRect[1])}) → (${Math.round(salvarColRect[0])},${Math.round(salvarColRect[1])})`);
    assert.ok(salvarRowRect[1] === limparRowRect[1] && salvarColRect[1] > limparRowRect[1], 'now stacked vertically');
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);
    await session.refreshTree(); // undo recreated the elements (new ids)

    step('Back to RUN mode: the same button works normally');
    await session.setMode('run');
    const b2: NodeDetails = await details(findNode('ElevatedButton')!);
    await runtime.simulatePointer('tap', b2.rect![0] + b2.rect![2] / 2, b2.rect![1] + b2.rect![3] / 2);
    await new Promise((r) => setTimeout(r, 500));
    await session.refreshTree();
    assert.ok(findNode('Text', '"Clientes salvos: 1"'), 'onPressed → salvarCliente() ran in RUN mode');
    console.log('  "Clientes salvos: 1" ✔');

    step('Phase 3: data binding + setState action, generated code runs in the app');
    const salvarText = findNode('Text', '"Salvar"')!;
    await session.select({ id: salvarText.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === salvarText.id && !!s.description, 15000, 'text selection');
    const { candidates } = await session.bindingCandidates('data');
    const salvosCandidate = candidates.find((c) => c.expression === "'$salvos'");
    assert.ok(salvosCandidate, `salvos offered: ${candidates.map((c) => c.expression).join(', ')}`);
    assert.equal(salvosCandidate!.group, 'State');
    assert.equal((await session.bindProperty('data', salvosCandidate!.id)).status, 'applied');
    assert.ok(fs.readFileSync(screen, 'utf8').includes("child: Text('$salvos'),"), 'bound (const removed)');
    await session.refreshTree();
    assert.ok(findNode('Text', '"1"'), 'the button label shows the state value');
    await session.select({ id: findNode('TextButton')!.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'TextButton' && !!s.description, 15000, 'button');
    const increment = (await session.stateActions()).find((a) => a.id === 'setState:inc:salvos');
    assert.ok(increment, 'setState action offered');
    assert.equal((await session.setEventAction('onPressed', { kind: 'state', id: increment!.id })).status, 'applied');
    assert.ok(fs.readFileSync(screen, 'utf8').includes('onPressed: () => setState(() => salvos++),'));
    await session.refreshTree();
    const limparRect = (await details(findNode('TextButton')!)).rect!;
    await runtime.simulatePointer('tap', limparRect[0] + limparRect[2] / 2, limparRect[1] + limparRect[3] / 2);
    await new Promise((r) => setTimeout(r, 500));
    await session.refreshTree();
    assert.ok(findNode('Text', '"2"') && findNode('Text', '"Clientes salvos: 2"'), 'generated setState ran; bound label rebuilt');
    console.log('  Text(\'$salvos\') + onPressed: () => setState(() => salvos++) → label "2" ✔');
    assert.equal(await session.undo(), true);
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);
    await session.refreshTree();

    step('AI agent (MCP): sees the user selection, screenshots, edits live, points at a widget');
    const bridge = new SessionBridge(session, new FileSnapshotSink(app), { projectRoot: app, vmServiceUri: started.wsUri, runtime: 'designer' });
    await session.select({ id: findNode('ElevatedButton')!.id });
    await waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'ElevatedButton' && !!s.description, 15000, 'user selection');
    bridge.schedule(0);
    await new Promise((r) => setTimeout(r, 200));
    const mcpLaunch = resolveAgentServerLaunch(
      {
        configured: path.join(repo, 'packages', 'designer_code_engine'),
        extensionPath: path.join(repo, 'packages', 'vscode_extension'),
        dartExecutable: 'dart',
      },
      app,
    );
    const agent = await McpClient.start(mcpLaunch.command, mcpLaunch.args);
    try {
      const seen = await agent.call('selection');
      assert.equal(seen.isError, false, JSON.stringify(seen.content));
      assert.equal(seen.structuredContent.selection.widget, 'ElevatedButton');
      assert.equal(seen.structuredContent.selection.file, 'lib/screens/cadastro_cliente.dart');
      console.log(`  agent sees the user's selection: ${seen.structuredContent.widget.node.className} at line ${seen.structuredContent.selection.line}`);

      const shot = await agent.call('screenshot', { maxSize: 400 });
      const image = shot.content.find((c: any) => c.type === 'image');
      assert.ok(image && Buffer.from(image.data, 'base64').subarray(1, 4).toString() === 'PNG', 'screenshot of the running app');
      console.log(`  screenshot: ${shot.content[0].text}`);

      const limparAt = original.split('\n').findIndex((l) => l.includes("const Text('Limpar')")) + 1;
      const limparColumn = original.split('\n')[limparAt - 1].indexOf('Text(') + 1;
      const edited = await agent.call('edit', {
        file: 'lib/screens/cadastro_cliente.dart',
        operation: 'setProperty',
        params: { target: { line: limparAt, column: limparColumn }, name: 'data', value: { kind: 'literal', value: 'Apagar' } },
      });
      assert.equal(edited.isError, false, JSON.stringify(edited.content));
      assert.equal(edited.structuredContent.reloaded, true, 'the agent edit hot-reloaded the app');
      assert.ok(fs.readFileSync(screen, 'utf8').includes("child: const Text('Apagar')"));
      await new Promise((r) => setTimeout(r, 500));
      await session.refreshTree();
      assert.ok(findNode('Text', '"Apagar"'), 'the running app shows the agent edit');
      console.log(`  agent edit → ${edited.structuredContent.label}; app shows "Apagar" ✔`);

      const fieldAt = original.split('\n').findIndex((l) => l.includes('TextField(')) + 1;
      const pointed = waitForEvent(session.onDidChangeSelection, (s) => s?.node.type === 'TextField', 15000, 'agent selection');
      const select = await agent.call('select_widget', {
        file: 'lib/screens/cadastro_cliente.dart',
        line: fieldAt,
        column: original.split('\n')[fieldAt - 1].indexOf('TextField(') + 1,
      });
      assert.equal(select.isError, false, JSON.stringify(select.content));
      await pointed;
      console.log('  agent pointed at the TextField → the designer selection followed ✔');

      fs.writeFileSync(screen, original);
      assert.equal((await agent.call('hot_reload')).isError, false);
    } finally {
      agent.stop();
      bridge.dispose();
    }
    const published = JSON.parse(fs.readFileSync(path.join(app, '.dart_tool', 'flutter_designer', 'session.json'), 'utf8'));
    assert.equal(published.active, false, 'session marked inactive for agents');

    console.log('\n✅ MVP vertical flow passed end to end.');
    session.dispose();
    runtime.dispose();
    reloader.dispose();
    vm.dispose();
  } finally {
    if (fs.readFileSync(screen, 'utf8') !== original) fs.writeFileSync(screen, original);
    await stopApp?.();
    await engine?.dispose();
  }
}

main().then(
  () => process.exit(0),
  (error) => {
    console.error('\n❌ E2E failed:', error);
    process.exit(1);
  },
);
