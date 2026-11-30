import * as vscode from 'vscode';
import { WidgetDefinitionInfo } from '../core/engine/codeEngine';
import { waitForEvent } from '../core/events';
import { Logger, describeError } from '../core/logger';
import { TreeNode } from '../core/runtime/protocol';
import { DesignSession, EditOutcome, pathToFileUri } from '../core/session/designSession';
import { findProjectRoot } from './environment';
import { DesignLauncher } from './launcher';
import { SessionManager } from './sessionManager';
import { PaletteProvider, definitionOf } from './views/paletteView';
import { PropertiesViewProvider } from './views/propertiesView';

/** Registers every Flutter Designer command (thin: delegates to the session). */
export function registerCommands(deps: {
  sessions: SessionManager;
  launcher: DesignLauncher;
  palette: PaletteProvider;
  properties: PropertiesViewProvider;
  log: vscode.LogOutputChannel;
  logger: Logger;
}): vscode.Disposable[] {
  const { sessions, launcher, palette, log, logger } = deps;

  const requireSession = (): DesignSession => {
    const session = sessions.session;
    if (!session) throw new Error('No design session. Run "Flutter Designer: Start Design Session".');
    return session;
  };

  /** Selects [node] (from a tree context menu) before acting on the selection. */
  const withTarget = async (node: unknown, action: (s: DesignSession) => Promise<EditOutcome | void>) => {
    const session = requireSession();
    const target = node as TreeNode | undefined;
    if (target?.id && session.selection?.node.id !== target.id) {
      const selected = waitForEvent(session.onDidChangeSelection, (s) => s?.node.id === target.id && !!s.description, 10000, 'selection');
      await session.select({ id: target.id });
      await selected;
    }
    await action(session);
  };

  const run = (fn: (...args: any[]) => Promise<unknown> | unknown) => async (...args: any[]) => {
    try {
      await fn(...args);
    } catch (error) {
      logger.warn(describeError(error));
      void vscode.window.showErrorMessage(describeError(error));
    }
  };

  const pickWidget = async (title: string): Promise<WidgetDefinitionInfo | undefined> => {
    const engine = await sessions.engineFor(projectRootOrThrow());
    const { widgets } = await engine.palette();
    const picked = await vscode.window.showQuickPick(
      widgets.map((w) => ({ label: w.displayName, description: `${w.group} › ${w.category}`, detail: w.description, w })),
      { title, matchOnDescription: true, matchOnDetail: true },
    );
    return picked?.w;
  };

  const projectRootOrThrow = (): string => {
    const root = findProjectRoot(vscode.window.activeTextEditor?.document.uri);
    if (!root) throw new Error('No Flutter project found.');
    return root;
  };

  const register = (id: string, fn: (...args: any[]) => unknown) => vscode.commands.registerCommand(id, run(fn));

  return [
    register('flutterDesigner.startDesignSession', () => launcher.startDesignSession()),
    register('flutterDesigner.enableProject', () => launcher.enableProject()),
    register('flutterDesigner.attach', () => launcher.attachToUri()),
    register('flutterDesigner.toggleMode', () => requireSession().toggleMode()),
    register('flutterDesigner.designMode', () => requireSession().setMode('design')),
    register('flutterDesigner.runMode', () => requireSession().setMode('run')),
    register('flutterDesigner.hotReload', () => requireSession().hotReload()),
    register('flutterDesigner.hotRestart', () => requireSession().hotRestart()),
    register('flutterDesigner.selectParent', () => requireSession().selectRelative('parent')),
    register('flutterDesigner.openSource', (node?: TreeNode) => withTarget(node, (s) => s.openSelectionSource())),
    register('flutterDesigner.undo', () => requireSession().undo()),
    register('flutterDesigner.redo', () => requireSession().redo()),
    register('flutterDesigner.deleteWidget', (node?: TreeNode) => withTarget(node, (s) => s.deleteSelected())),
    register('flutterDesigner.duplicateWidget', (node?: TreeNode) => withTarget(node, (s) => s.duplicateSelected())),
    register('flutterDesigner.unwrap', (node?: TreeNode) => withTarget(node, (s) => s.unwrapSelected())),
    register('flutterDesigner.moveUp', (node?: TreeNode) => withTarget(node, (s) => s.moveSelected('up'))),
    register('flutterDesigner.moveDown', (node?: TreeNode) => withTarget(node, (s) => s.moveSelected('down'))),
    register('flutterDesigner.wrapWith', (node?: TreeNode) =>
      withTarget(node, async (s) => {
        const wrappers = await s.engine.wrappers();
        const picked = await vscode.window.showQuickPick(
          wrappers.map((w) => ({ label: w.displayName, description: w.category, id: w.id })),
          { title: `Wrap ${s.selection?.node.type ?? 'widget'} with…` },
        );
        if (picked) return s.wrapSelected(picked.id);
      }),
    ),
    register('flutterDesigner.placeWidget', async (node?: unknown) => {
      const session = requireSession();
      const definition = definitionOf(node) ?? (await pickWidget('Place which widget in the app?'));
      if (!definition) return;
      await session.beginPlacement(definition.id, definition.displayName);
      vscode.window.setStatusBarMessage(`Flutter Designer: click in the app where ${definition.displayName} should go (Esc cancels)`, 8000);
    }),
    register('flutterDesigner.insertIntoSelection', async (node?: unknown) => {
      const session = requireSession();
      const definition = definitionOf(node) ?? (await pickWidget('Insert which widget into the selection?'));
      if (definition) await session.insertIntoSelected(definition.id);
    }),
    register('flutterDesigner.refreshPalette', () => palette.refresh()),
    register('flutterDesigner.copyWidget', (node?: TreeNode) => withTarget(node, async (s) => void (await s.copySelected()))),
    register('flutterDesigner.cutWidget', (node?: TreeNode) => withTarget(node, (s) => s.cutSelected())),
    register('flutterDesigner.pasteWidget', (node?: TreeNode) => withTarget(node, (s) => s.pasteIntoSelection())),
    register('flutterDesigner.extractWidget', (node?: TreeNode) =>
      withTarget(node, async (s) => {
        // Reuse the Dart Analysis Server's own "Extract Widget" refactoring.
        const d = s.selection?.description;
        if (!d) throw new Error('Select a widget first.');
        const document = await vscode.workspace.openTextDocument(vscode.Uri.file(s.selection!.path));
        const range = new vscode.Range(document.positionAt(d.node.offset), document.positionAt(d.node.end));
        await vscode.window.showTextDocument(document, { selection: range, viewColumn: vscode.ViewColumn.One });
        const actions =
          (await vscode.commands.executeCommand<vscode.CodeAction[]>(
            'vscode.executeCodeActionProvider',
            document.uri,
            range,
            vscode.CodeActionKind.RefactorExtract.value,
          )) ?? [];
        const extract = actions.find((a) => /extract widget/i.test(a.title));
        if (!extract) throw new Error('The Dart analysis server offered no "Extract Widget" refactoring here.');
        if (extract.edit) await vscode.workspace.applyEdit(extract.edit);
        if (extract.command) await vscode.commands.executeCommand(extract.command.command, ...(extract.command.arguments ?? []));
        if (document.isDirty) await document.save();
        await s.hotReload();
        await s.refreshTree();
      }),
    ),
    register('flutterDesigner.discoverPackage', (node?: { name?: string }) => (node?.name ? palette.discover(node.name) : undefined)),
    register('flutterDesigner.showLog', () => log.show()),
    register('flutterDesigner.revealInDesigner', async () => {
      const session = requireSession();
      const editor = vscode.window.activeTextEditor;
      if (!editor || editor.document.languageId !== 'dart') return;
      const description = await session.engine.describeWidget(editor.document.uri.fsPath, editor.document.getText(), {
        offset: editor.document.offsetAt(editor.selection.active),
      });
      const node = await session.select({
        file: pathToFileUri(editor.document.uri.fsPath),
        line: description.node.line,
        column: description.node.column,
      });
      if (!node) {
        void vscode.window.showInformationMessage(
          `${description.node.displayName} is not on screen right now (it may be in another route, a collapsed branch or a builder).`,
        );
      }
    }),
  ];
}
