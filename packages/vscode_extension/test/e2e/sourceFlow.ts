/**
 * Properties follow the cursor (official tools plan, phase 6), with the real
 * engine and NO app: the widget constructor around the editor cursor is
 * selected, described with typed properties, edited through the normal
 * session (transaction, undo), and the selection follows the edit.
 *
 * Usage: node out/test/e2e/sourceFlow.js
 */
import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { CodeEngineProcess, resolveEngineLaunch } from '../../src/core/engine/codeEngine';
import { waitForEvent } from '../../src/core/events';
import { EditHistory } from '../../src/core/history/editHistory';
import { ConsoleLogger } from '../../src/core/logger';
import { ReloadCoordinator } from '../../src/core/reload/hotReload';
import { SourceRuntime } from '../../src/core/runtime/sourceRuntime';
import { DesignSession, SelectionState } from '../../src/core/session/designSession';
import { FileDocumentStore, ScriptedInteraction } from '../../src/core/session/ports';

const repo = path.resolve(__dirname, '..', '..', '..', '..', '..');
const app = path.join(repo, 'examples', 'cadastro_app');
const screen = path.join(app, 'lib', 'screens', 'cadastro_cliente.dart');
const log = new ConsoleLogger('[source]', process.argv.includes('--verbose'));

async function main(): Promise<void> {
  const original = fs.readFileSync(screen, 'utf8');
  let engine: CodeEngineProcess | undefined;
  try {
    engine = await CodeEngineProcess.start(
      resolveEngineLaunch({ configured: path.join(repo, 'packages', 'designer_code_engine'), extensionPath: path.join(repo, 'packages', 'vscode_extension'), dartExecutable: 'dart' }),
      app,
      undefined,
      log,
    );
    const documents = new FileDocumentStore();
    const runtime = new SourceRuntime(engine, documents);
    const session = new DesignSession({
      runtime,
      engine,
      documents,
      reload: new ReloadCoordinator({ reload: async () => undefined, restart: async () => undefined }, runtime.onReassembled, log, () => 0, 30000, () => false),
      history: new EditHistory(),
      ui: new ScriptedInteraction(),
      logger: log,
      projectRoot: app,
    });
    await session.start();

    console.log("▶ cursor inside Text('Salvar') → the Text is selected with typed properties");
    const described = (s: SelectionState | undefined) => !!s?.description;
    let selected = waitForEvent(session.onDidChangeSelection, described, 60000, 'selection');
    await runtime.selectAtCursor(screen, original.indexOf("'Salvar'") + 2);
    let state = (await selected)!;
    assert.equal(state.node.type, 'Text');
    assert.equal(path.normalize(state.path), path.normalize(screen));
    assert.ok(state.description!.properties.some((p) => p.name === 'data'), 'typed properties of Text');
    assert.deepEqual(state.node.ancestors.map((a) => a.type).slice(0, 1), ['ElevatedButton'], 'ancestors from the source');

    console.log('▶ the tree is the outline of the file');
    const tree = await session.refreshTree();
    assert.ok(tree && tree.nodeCount > 5);

    console.log('▶ cursor outside any widget → no selection');
    const cleared = waitForEvent(session.onDidChangeSelection, (s) => s === undefined, 10000, 'clear');
    await runtime.selectAtCursor(screen, 0);
    await cleared;

    console.log("▶ edit Text.data → the file changes (no app, no reload) → selection follows");
    selected = waitForEvent(session.onDidChangeSelection, described, 30000, 'selection');
    await runtime.selectAtCursor(screen, original.indexOf("'Salvar'") + 2);
    await selected;
    const reselected = waitForEvent(session.onDidChangeSelection, (s) => described(s) && s!.node.type === 'Text', 30000, 'reselection');
    assert.equal((await session.setProperty('data', { kind: 'literal', value: 'Gravar' })).status, 'applied');
    assert.ok(fs.readFileSync(screen, 'utf8').includes("Text('Gravar')"));
    state = (await reselected)!;
    assert.match(JSON.stringify(state.description!.properties.find((p) => p.name === 'data')?.value ?? {}), /Gravar/, 'the panel shows the new value');

    console.log('▶ undo → byte-identical');
    assert.equal(await session.undo(), true);
    assert.equal(fs.readFileSync(screen, 'utf8'), original);
    console.log('\n✅ Properties from code (no app) passed.');
    session.dispose();
    runtime.dispose();
  } finally {
    if (fs.readFileSync(screen, 'utf8') !== original) fs.writeFileSync(screen, original);
    await engine?.dispose();
  }
}

main().then(
  () => process.exit(0),
  (e) => {
    console.error('\n❌ Source flow failed:', e);
    process.exit(1);
  },
);
