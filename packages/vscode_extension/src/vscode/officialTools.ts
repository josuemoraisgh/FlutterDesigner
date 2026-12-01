import * as vscode from 'vscode';
import { ComponentInfo, isRunnable } from '../core/components/components';
import { EditResult } from '../core/engine/codeEngine';
import { Logger, describeError } from '../core/logger';
import { findProjectRoot } from './environment';
import { SessionManager } from './sessionManager';

/** Variations offered for `@Preview` generation (engine `addPreview`). */
const VARIATIONS: { id: string; label: string; picked: boolean }[] = [
  { id: 'light', label: 'Light', picked: true },
  { id: 'dark', label: 'Dark', picked: true },
  { id: 'largeText', label: 'Large text (2×)', picked: false },
  { id: 'phone', label: 'Phone size (390×844)', picked: false },
  { id: 'tablet', label: 'Tablet size (820×1180)', picked: false },
];

/**
 * Widget Preview by composition (ADR 0013, phase 4): the designer writes
 * official `@Preview` functions for a component — variations side by side,
 * with design-time values — and shows them in Flutter's own Widget Preview
 * (through Dart-Code, which runs `flutter widget-preview`).
 */
export function registerOfficialToolCommands(sessions: SessionManager, logger: Logger): vscode.Disposable[] {
  const openWidgetPreview = async (): Promise<void> => {
    const commands = await vscode.commands.getCommands(true);
    if (commands.includes('flutter.showWidgetPreview')) {
      await vscode.commands.executeCommand('flutter.showWidgetPreview');
    } else {
      void vscode.window.showWarningMessage(
        'The Flutter Widget Preview is provided by the Flutter extension (Dart-Code). Install or update it, or run `flutter widget-preview start` in a terminal.',
      );
    }
  };

  const addPreview = async (target?: { file: string; name: string }): Promise<void> => {
    try {
      const chosen = target ?? (await pickComponent(sessions));
      if (!chosen) return;
      const picks = await vscode.window.showQuickPick(
        VARIATIONS.map((v) => ({ label: v.label, picked: v.picked, id: v.id })),
        { canPickMany: true, title: `@Preview for ${chosen.name}: variations` },
      );
      if (!picks || picks.length === 0) return;
      const root = findProjectRoot(vscode.Uri.file(chosen.file));
      if (!root) throw new Error('The component is not inside a Flutter project.');
      const engine = await sessions.engineFor(root);
      const document = await vscode.workspace.openTextDocument(chosen.file);
      const result = await engine.edit(chosen.file, document.getText(), 'addPreview', { className: chosen.name, variations: picks.map((p) => p.id) });
      if (result.status !== 'ok') {
        void vscode.window.showErrorMessage('message' in result ? result.message : `Could not add a @Preview for ${chosen.name}.`);
        return;
      }
      await applyEngineEdit(document, result);
      logger.info(`${result.label} in ${chosen.file}`);
      const choice = await vscode.window.showInformationMessage(`${result.label}.`, 'Open Widget Preview');
      if (choice === 'Open Widget Preview') await openWidgetPreview();
    } catch (error) {
      void vscode.window.showErrorMessage(describeError(error));
    }
  };

  return [
    vscode.commands.registerCommand('flutterDesigner.openWidgetPreview', openWidgetPreview),
    vscode.commands.registerCommand('flutterDesigner.addComponentPreview', addPreview),
  ];
}

async function pickComponent(sessions: SessionManager): Promise<{ file: string; name: string } | undefined> {
  const root = findProjectRoot(vscode.window.activeTextEditor?.document.uri) ?? firstRoot();
  if (!root) throw new Error('Open a Flutter project (a folder with pubspec.yaml) first.');
  const engine = await sessions.engineFor(root);
  const components: ComponentInfo[] = (await engine.components()).filter((c) => isRunnable(c.kind) && c.kind !== 'preview');
  const item = await vscode.window.showQuickPick(
    components.map((c) => ({ label: c.name, description: `${c.kind} · ${c.package}`, detail: vscode.workspace.asRelativePath(c.file), component: c })),
    { title: 'Flutter Designer: add a @Preview for a component', matchOnDescription: true, matchOnDetail: true },
  );
  return item ? { file: item.component.file, name: item.component.name } : undefined;
}

function firstRoot(): string | undefined {
  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    const root = findProjectRoot(folder.uri);
    if (root) return root;
  }
  return undefined;
}

/** Applies an engine edit result to [document] and saves it. */
export async function applyEngineEdit(document: vscode.TextDocument, result: Extract<EditResult, { status: 'ok' }>): Promise<void> {
  const edit = new vscode.WorkspaceEdit();
  const range = new vscode.Range(document.positionAt(result.edit.offset), document.positionAt(result.edit.offset + result.edit.length));
  edit.replace(document.uri, range, result.edit.replacement);
  await vscode.workspace.applyEdit(edit);
  await document.save();
}
