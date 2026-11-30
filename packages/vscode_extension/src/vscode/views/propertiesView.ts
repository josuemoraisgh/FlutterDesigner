import * as crypto from 'crypto';
import * as vscode from 'vscode';
import { Logger, describeError } from '../../core/logger';
import { DesignSession, SelectionState } from '../../core/session/designSession';

/** Messages from the webview. */
type FromWebview =
  | { type: 'ready' }
  | { type: 'setProperty'; name: string; value: Record<string, unknown>; overwriteExpression?: boolean }
  | { type: 'removeProperty'; name: string }
  | { type: 'openSource'; offset?: number }
  | { type: 'selectSource'; line: number; column: number }
  | { type: 'insertIntoSlot'; slot: string }
  | { type: 'command'; command: string };

/**
 * Property editor. The webview renders editors from the engine's typed
 * description; every change becomes a semantic engine edit (never text
 * manipulation in the UI).
 */
export class PropertiesViewProvider implements vscode.WebviewViewProvider {
  static readonly viewId = 'flutterDesigner.properties';
  private view: vscode.WebviewView | undefined;
  private session: DesignSession | undefined;
  private sessionDisposables: { dispose(): void }[] = [];

  constructor(
    private readonly extensionUri: vscode.Uri,
    private readonly logger: Logger,
    private readonly pickWidgetForSlot: (slot: string) => Promise<void>,
  ) {}

  setSession(session: DesignSession | undefined): void {
    for (const d of this.sessionDisposables) d.dispose();
    this.sessionDisposables = [];
    this.session = session;
    if (session) {
      this.sessionDisposables.push(
        session.onDidChangeSelection((s) => this.post({ type: 'selection', state: this.serialize(s) })),
        session.onBusy((busy) => this.post({ type: 'busy', value: busy })),
      );
    }
    this.post({ type: 'selection', state: session ? this.serialize(session.selection) : null, connected: !!session });
  }

  focus(): void {
    this.view?.show(false);
    this.post({ type: 'focusPrimary' });
  }

  private serialize(state: SelectionState | undefined) {
    if (!state) return null;
    return { node: state.node, description: state.description ?? null, error: state.error ?? null, path: state.path };
  }

  private post(message: unknown): void {
    void this.view?.webview.postMessage(message);
  }

  resolveWebviewView(view: vscode.WebviewView): void {
    this.view = view;
    const media = vscode.Uri.joinPath(this.extensionUri, 'media');
    const script = vscode.Uri.joinPath(this.extensionUri, 'out', 'webview', 'properties.js');
    view.webview.options = { enableScripts: true, localResourceRoots: [media, vscode.Uri.joinPath(this.extensionUri, 'out', 'webview')] };
    const nonce = crypto.randomBytes(16).toString('base64');
    const csp = [
      "default-src 'none'",
      `style-src ${view.webview.cspSource}`,
      `script-src 'nonce-${nonce}'`,
      `img-src ${view.webview.cspSource} data:`,
    ].join('; ');
    view.webview.html = `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="${csp}">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<link rel="stylesheet" href="${view.webview.asWebviewUri(vscode.Uri.joinPath(media, 'properties.css'))}">
</head>
<body>
<div id="root"><p class="empty">Start a design session and select a widget.</p></div>
<script nonce="${nonce}" src="${view.webview.asWebviewUri(script)}"></script>
</body>
</html>`;
    view.webview.onDidReceiveMessage((message: FromWebview) => void this.handle(message));
    view.onDidChangeVisibility(() => {
      if (view.visible) this.post({ type: 'selection', state: this.serialize(this.session?.selection), connected: !!this.session });
    });
  }

  private async handle(message: FromWebview): Promise<void> {
    const session = this.session;
    if (message.type === 'ready') {
      this.post({ type: 'selection', state: this.serialize(session?.selection), connected: !!session });
      return;
    }
    if (message.type === 'command') {
      await vscode.commands.executeCommand(message.command);
      return;
    }
    if (!session) return;
    try {
      switch (message.type) {
        case 'setProperty':
          await session.setProperty(message.name, message.value, { overwriteExpression: message.overwriteExpression });
          break;
        case 'removeProperty':
          await session.removeProperty(message.name);
          break;
        case 'openSource': {
          const s = session.selection;
          if (!s) return;
          const document = await vscode.workspace.openTextDocument(vscode.Uri.file(s.path));
          const position =
            message.offset !== undefined
              ? document.positionAt(message.offset)
              : new vscode.Position(s.node.location!.line - 1, s.node.location!.column - 1);
          await vscode.window.showTextDocument(document, { selection: new vscode.Range(position, position), viewColumn: vscode.ViewColumn.One });
          break;
        }
        case 'selectSource': {
          const s = session.selection;
          if (!s?.node.location) return;
          await session.select({ file: s.node.location.file, line: message.line, column: message.column });
          break;
        }
        case 'insertIntoSlot':
          await this.pickWidgetForSlot(message.slot);
          break;
      }
    } catch (error) {
      this.logger.warn(describeError(error));
      void vscode.window.showErrorMessage(describeError(error));
    }
  }
}
