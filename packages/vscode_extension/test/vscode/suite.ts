/**
 * Runs INSIDE a VS Code extension host (with the real Dart-Code extension):
 * exercises the VS Code layer end to end — command → Dart-Code debug session
 * → `dart.debuggerUris` → runtime connection → views → WorkspaceEdit/save →
 * hot reload (DAP) → undo — on the example app.
 */
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as path from 'node:path';
import * as vscode from 'vscode';
import type { FlutterDesignerApi } from '../../src/extension';
import { waitForEvent } from '../../src/core/events';
import { TreeNode } from '../../src/core/runtime/protocol';

function flatten(nodes: TreeNode[], out: TreeNode[] = []): TreeNode[] {
  for (const n of nodes) {
    out.push(n);
    flatten(n.children, out);
  }
  return out;
}

async function until<T>(what: string, fn: () => T | undefined | false, timeoutMs: number): Promise<T> {
  const end = Date.now() + timeoutMs;
  for (;;) {
    const value = fn();
    if (value) return value;
    if (Date.now() > end) throw new Error(`Timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 250));
  }
}

export async function run(): Promise<void> {
  const log = (m: string) => console.log(`[vscode-it] ${m}`);
  const extension = vscode.extensions.getExtension<FlutterDesignerApi>('flutter-designer.flutter-designer');
  assert.ok(extension, 'extension installed');
  const api = await extension.activate();
  log('activated');
  api.sessions.onDidChangeState((state) => log(`state: ${state.kind}${'detail' in state ? ` — ${state.detail}` : ''}`));
  vscode.debug.registerDebugAdapterTrackerFactory('dart', {
    createDebugAdapterTracker: () => ({
      onDidSendMessage: (m: any) => {
        if (m.type === 'event' && m.event === 'output' && m.body?.output) {
          const text = String(m.body.output).trim();
          if (text && !text.includes('ERR: Display')) log(`dap: ${text.substring(0, 300)}`);
        } else if (m.type === 'event' && typeof m.event === 'string' && (m.event.startsWith('dart.') || m.event.startsWith('flutter.app'))) {
          log(`dap event: ${m.event}`);
        }
      },
      onError: (e: Error) => log(`dap error: ${e.message}`),
      onExit: (code?: number) => log(`dap exit: ${code}`),
    }),
  });

  const commands = await vscode.commands.getCommands(true);
  for (const id of [
    'flutterDesigner.startDesignSession',
    'flutterDesigner.toggleMode',
    'flutterDesigner.undo',
    'flutterDesigner.wrapWith',
    'flutterDesigner.configureAgents',
    'flutterDesigner.copySelectionForAgent',
  ]) {
    assert.ok(commands.includes(id), `${id} registered`);
  }

  const app = path.resolve(__dirname, '..', '..', '..', '..', '..', 'examples', 'cadastro_app');
  const screen = path.join(app, 'lib', 'screens', 'cadastro_cliente.dart');
  const document = await vscode.workspace.openTextDocument(screen);
  await vscode.window.showTextDocument(document);
  const original = document.getText();

  const groups = await api.palette.getChildren();
  const sdk = groups.find((g: any) => g.name === 'Flutter SDK')!;
  const categories = await api.palette.getChildren(sdk);
  let sdkWidgets = 0;
  for (const c of categories) sdkWidgets += (await api.palette.getChildren(c)).length;
  log(`palette: ${categories.length} SDK categories, ${sdkWidgets} SDK widgets`);
  assert.ok(sdkWidgets > 40);

  try {
    log('executing flutterDesigner.startDesignSession (Dart-Code debug session)…');
    await vscode.commands.executeCommand('flutterDesigner.startDesignSession');
    await until('designer connection', () => api.sessions.state.kind === 'connected' || (api.sessions.state.kind === 'error' && (() => { throw new Error(api.sessions.state.kind === 'error' ? api.sessions.state.detail : ''); })()), 480000);
    const session = api.sessions.session!;
    log(`connected: ${api.sessions.state.kind === 'connected' ? api.sessions.state.detail : ''}`);
    assert.ok(vscode.debug.activeDebugSession, 'a VS Code debug session drives the app');

    const roots = api.tree.getChildren();
    assert.ok(roots.length > 0, 'Widget Tree view has content');
    const all = () => flatten(session.tree?.roots ?? []);
    assert.ok(all().some((n) => n.type === 'ElevatedButton'));

    await vscode.commands.executeCommand('flutterDesigner.designMode');
    assert.equal(session.mode, 'design');

    const padding = all().find((n) => n.type === 'Padding')!;
    const textFieldBefore = (await session.runtime.getNode({ id: all().find((n) => n.type === 'TextField')!.id })).rect!;
    const selected = waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === padding.id && !!s.description, 30000, 'selection');
    await session.select({ id: padding.id });
    await selected;
    assert.equal(api.tree.getParent(padding)?.type, 'Scaffold', 'tree view parent mapping');

    // AI agents: the live session (with the user's selection) is published for the MCP server.
    const snapshotFile = path.join(app, '.dart_tool', 'flutter_designer', 'session.json');
    await until('session published for agents', () => {
      if (!fs.existsSync(snapshotFile)) return false;
      const published = JSON.parse(fs.readFileSync(snapshotFile, 'utf8'));
      return published.active === true && published.selection?.widget === 'Padding' && typeof published.vmServiceUri === 'string';
    }, 15000);
    await vscode.commands.executeCommand('flutterDesigner.copySelectionForAgent');
    const copied = await vscode.env.clipboard.readText();
    assert.match(copied, /`Padding` at lib\/screens\/cadastro_cliente\.dart:\d+:\d+/);
    assert.match(copied, /```dart\nPadding\(/);
    log('agent context: session.json published; selection copied for the AI chat');

    log('editing Padding.padding through the session (WorkspaceEdit + save + reload)…');
    const outcome = await session.setProperty('padding', { kind: 'edgeInsets', mode: 'all', left: 40, top: 40, right: 40, bottom: 40 });
    assert.equal(outcome.status, 'applied', JSON.stringify(outcome));
    assert.ok(document.getText().includes('EdgeInsets.all(40)'), 'editor buffer updated');
    assert.equal(document.isDirty, false, 'saved');
    await session.refreshTree();
    const textFieldAfter = (await session.runtime.getNode({ id: all().find((n) => n.type === 'TextField')!.id })).rect!;
    log(`TextField x ${textFieldBefore[0]} → ${textFieldAfter[0]}`);
    assert.equal(textFieldAfter[0] - textFieldBefore[0], 24);

    await vscode.commands.executeCommand('flutterDesigner.undo');
    await until('undo applied', () => document.getText() === original, 30000);
    log('undo restored the file');

    await vscode.commands.executeCommand('flutterDesigner.runMode');
    assert.equal(session.mode, 'run');
    log('✅ VS Code integration passed');
  } finally {
    if (document.getText() !== original) {
      const edit = new vscode.WorkspaceEdit();
      edit.replace(document.uri, new vscode.Range(document.positionAt(0), document.positionAt(document.getText().length)), original);
      await vscode.workspace.applyEdit(edit);
      await document.save();
    }
    await vscode.debug.stopDebugging();
  }

  // ---- Basic mode: a plain F5 session (no designer entrypoint) -----------
  await until('previous session closed', () => api.sessions.state.kind === 'idle', 60000);
  const folder = vscode.workspace.workspaceFolders?.[0];
  const toolArgs = vscode.workspace.getConfiguration('flutterDesigner').get<string[]>('extraRunArgs', []);
  try {
    for (let attempt = 1; attempt <= 3; attempt++) {
      log(`basic mode: plain Flutter debug session (attempt ${attempt})…`);
      await vscode.debug.startDebugging(folder, {
        type: 'dart',
        request: 'launch',
        name: 'Plain F5',
        program: path.join(app, 'lib', 'main.dart'),
        cwd: app,
        deviceId: 'windows',
        toolArgs,
      });
      try {
        await until(
          'basic mode connection',
          () => api.sessions.state.kind === 'connected' && api.sessions.state.detail.includes('basic mode'),
          attempt < 3 ? 240000 : 480000,
        );
        break;
      } catch (error) {
        if (vscode.debug.activeDebugSession || attempt === 3) throw error; // app running but not connected: real failure
        log('plain session ended before connecting (Windows build race?) — retrying');
      }
    }
    const basic = api.sessions.session!;
    assert.equal(basic.runtime.kind, 'inspector');
    log(`basic mode connected: ${api.sessions.state.kind === 'connected' ? api.sessions.state.detail : ''}`);
    const basicNodes = flatten(basic.tree?.roots ?? []);
    assert.ok(basicNodes.some((n) => n.type === 'ElevatedButton'), 'Inspector summary tree');
    await vscode.commands.executeCommand('flutterDesigner.designMode');
    assert.equal(basic.mode, 'design');
    const text = basicNodes.find((n) => n.label === '"Salvar"')!;
    const picked = waitForEvent(basic.onDidChangeSelection, (s) => s?.node.label === '"Salvar"' && !!s.description, 60000, 'basic selection');
    await basic.select({ id: text.id });
    const state = (await picked)!;
    log(`basic mode selected ${state.node.type} at line ${state.node.location!.line} with ${state.description!.properties.length} properties`);
    await vscode.commands.executeCommand('flutterDesigner.runMode');
    assert.equal(basic.mode, 'run');
    log('✅ basic mode integration passed');
  } finally {
    await vscode.debug.stopDebugging();
  }

  // A dependency added to the pubspec is resolved and analyzed with no user
  // action: pub get (if nobody else ran it), engine re-analysis, profile.
  const pubspecPath = path.join(app, 'pubspec.yaml');
  const lockPath = path.join(app, 'pubspec.lock');
  const originalPubspec = fs.readFileSync(pubspecPath, 'utf8');
  const originalLock = fs.readFileSync(lockPath, 'utf8');
  try {
    await api.dependencies.sync(app, false); // what opening the Dependencies view does
    assert.ok(api.dependencies.profilesOf(app), 'initial dependency profiles');
    assert.ok(!api.dependencies.profilesOf(app)!.some((p) => p.name === 'provider'), 'provider is not a dependency yet');
    log('adding provider to pubspec.yaml (no command)…');
    fs.writeFileSync(pubspecPath, originalPubspec.replace(/^dependencies:\r?\n/m, (m) => `${m}  provider: ^6.1.5\n`));
    await until('provider resolved and analyzed', () => !!api.dependencies.profilesOf(app)?.some((p) => p.name === 'provider'), 300000);
    const provider = api.dependencies.profilesOf(app)!.find((p) => p.name === 'provider')!;
    assert.ok(provider.state.lookups.some((l) => l.startsWith('context.watch<T>()')), JSON.stringify(provider.state));
    assert.ok(fs.readFileSync(path.join(app, '.dart_tool', 'package_config.json'), 'utf8').includes('"name": "provider"'), 'pub get ran');
    log(`✅ dependency pipeline: provider ${provider.version} learned (${provider.state.lookups.join(', ')})`);
  } finally {
    fs.writeFileSync(pubspecPath, originalPubspec);
    fs.writeFileSync(lockPath, originalLock);
    await new Promise<void>((resolve) => {
      const child = spawn('flutter', ['pub', 'get'], { cwd: app, shell: true, windowsHide: true });
      child.on('exit', () => resolve());
    });
  }
}
