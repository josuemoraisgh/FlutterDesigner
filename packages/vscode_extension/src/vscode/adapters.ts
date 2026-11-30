import * as vscode from 'vscode';
import { HotReloader } from '../core/reload/hotReload';
import { Choice, DocumentStore, UserInteraction } from '../core/session/ports';
import { minimalDiff } from '../core/text/textDiff';

/**
 * Documents through VS Code's text model: reads include unsaved changes, and
 * edits go through WorkspaceEdit (so the editor's own undo also works) with
 * only the minimal changed range replaced.
 */
export class VsCodeDocumentStore implements DocumentStore {
  private async document(path: string): Promise<vscode.TextDocument> {
    return vscode.workspace.openTextDocument(vscode.Uri.file(path));
  }

  async read(path: string): Promise<string> {
    return (await this.document(path)).getText();
  }

  async replace(path: string, expected: string, next: string): Promise<boolean> {
    const document = await this.document(path);
    if (document.getText() !== expected) return false;
    const diff = minimalDiff(expected, next);
    const edit = new vscode.WorkspaceEdit();
    edit.replace(
      document.uri,
      new vscode.Range(document.positionAt(diff.offset), document.positionAt(diff.offset + diff.length)),
      diff.replacement,
    );
    return vscode.workspace.applyEdit(edit);
  }

  async save(path: string): Promise<void> {
    const document = await this.document(path);
    if (document.isDirty) await document.save();
  }
}

/** Prompts and notifications with native VS Code UI. */
export class VsCodeInteraction implements UserInteraction {
  constructor(private readonly focusPropertiesView: () => void) {}

  async pick(message: string, options: Choice[]): Promise<string | undefined> {
    const picked = await vscode.window.showQuickPick(
      options.map((o) => ({ label: o.label, description: o.description, id: o.id })),
      { title: 'Flutter Designer', placeHolder: message, ignoreFocusOut: true },
    );
    return picked?.id;
  }

  input(prompt: string, placeholder?: string, value?: string): Promise<string | undefined> {
    return Promise.resolve(
      vscode.window.showInputBox({ title: 'Flutter Designer', prompt, placeHolder: placeholder, value, ignoreFocusOut: true }),
    );
  }

  info(message: string): void {
    void vscode.window.showInformationMessage(message);
  }

  error(message: string): void {
    void vscode.window.showErrorMessage(message.split('\n')[0], ...(message.includes('\n') ? ['Show Details'] : [])).then((choice) => {
      if (choice) void vscode.window.showErrorMessage(message, { modal: true });
    });
  }

  async openSource(location: { path: string; line: number; column: number }): Promise<void> {
    const document = await vscode.workspace.openTextDocument(vscode.Uri.file(location.path));
    const position = new vscode.Position(location.line - 1, location.column - 1);
    await vscode.window.showTextDocument(document, {
      selection: new vscode.Range(position, position),
      viewColumn: vscode.ViewColumn.One,
      preserveFocus: false,
    });
  }

  focusProperties(): void {
    this.focusPropertiesView();
  }

  async writeClipboard(text: string): Promise<void> {
    await vscode.env.clipboard.writeText(text);
  }
}

/**
 * Hot reload through the Dart debug adapter of the VS Code debug session
 * (progress shows in VS Code like a normal reload). Falls back to [fallback]
 * when the session is gone.
 */
export class DapHotReloader implements HotReloader {
  constructor(private readonly session: () => vscode.DebugSession | undefined, private readonly fallback: HotReloader) {}

  async reload(reason = 'manual'): Promise<void> {
    const session = this.session();
    if (!session) return this.fallback.reload(reason);
    await session.customRequest('hotReload', { reason });
  }

  async restart(): Promise<void> {
    const session = this.session();
    if (!session) return this.fallback.restart();
    await session.customRequest('hotRestart', { reason: 'manual' });
  }
}

/** Designer log as a VS Code LogOutputChannel (technical details stay here). */
export function createLogger(channel: vscode.LogOutputChannel) {
  // Integration tests mirror the log to stdout.
  const mirror = process.env.FLUTTER_DESIGNER_LOG_TO_CONSOLE ? (level: string, m: string) => console.log(`[designer:${level}] ${m}`) : undefined;
  return {
    trace: (m: string) => (channel.trace(m), mirror?.('trace', m)),
    info: (m: string) => (channel.info(m), mirror?.('info', m)),
    warn: (m: string) => (channel.warn(m), mirror?.('warn', m)),
    error: (m: string, e?: unknown) => {
      const text = e ? `${m}: ${e instanceof Error ? e.stack ?? e.message : String(e)}` : m;
      channel.error(text);
      mirror?.('error', text);
    },
  };
}
