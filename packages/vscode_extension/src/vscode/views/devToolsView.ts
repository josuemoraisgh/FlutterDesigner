import * as vscode from 'vscode';
import { DevToolsPage, DevToolsServer, chooseDtd, devToolsPageUrl } from '../../core/devtools/devtools';
import { Logger, describeError } from '../../core/logger';
import { DesignSession } from '../../core/session/designSession';
import { findProjectRoot } from '../environment';
import { SessionManager } from '../sessionManager';

function workspaceProjectRoot(): string | undefined {
  const active = findProjectRoot(vscode.window.activeTextEditor?.document.uri);
  if (active) return active;
  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    const root = findProjectRoot(folder.uri);
    if (root) return root;
  }
  return undefined;
}

/**
 * An official DevTools page (Inspector, Editor Sidebar…) inside the
 * designer's container, unmodified and from the user's SDK (ADR 0013).
 * The server starts only when a page is first shown. The page follows the
 * connected app; selection with the Inspector is kept in step by the
 * designer runtime, inside the app.
 */
export class DevToolsPageView implements vscode.WebviewViewProvider, vscode.Disposable {
  private view: vscode.WebviewView | undefined;
  private readonly subscription: vscode.Disposable;
  private dtdUri: string | undefined;
  private dtdLooked = false;

  constructor(
    readonly viewId: string,
    private readonly page: DevToolsPage,
    private readonly title: string,
    private readonly needsApp: boolean,
    /** Pages driven by the editor (Sidebar) need Dart-Code's tooling daemon. */
    private readonly needsDtd: boolean,
    /** The Inspector: while shown, designer selections are announced to it. */
    private readonly followsSelection: boolean,
    private readonly server: DevToolsServer,
    private readonly sessions: SessionManager,
    private readonly logger: Logger,
  ) {
    this.subscription = sessions.onDidChangeSession((s) => {
      void this.announce(this.view?.visible ?? false);
      void this.render(s);
    });
  }

  resolveWebviewView(view: vscode.WebviewView): void {
    this.view = view;
    view.webview.options = { enableScripts: true };
    view.onDidChangeVisibility(() => {
      void this.announce(view.visible);
      if (view.visible) void this.render(this.sessions.session);
    });
    void this.render(this.sessions.session);
  }

  /** Debuggers print every announced selection: only while the Inspector is shown. */
  private async announce(visible: boolean): Promise<void> {
    if (!this.followsSelection) return;
    try {
      await this.sessions.session?.runtime.setInspectorSync(visible);
    } catch (error) {
      this.logger.warn(`Inspector selection sync: ${describeError(error)}`);
    }
  }

  private async render(session: DesignSession | undefined): Promise<void> {
    const view = this.view;
    if (!view?.visible) return;
    const vmServiceUri = this.sessions.vmServiceUri;
    if (this.needsApp && (!session || !vmServiceUri)) {
      view.webview.html = this.message(`Start a design session (or run a component) to see the ${this.title} of the running app.`);
      return;
    }
    try {
      view.webview.html = this.message(`Starting ${this.title}…`);
      const projectRoot = session?.projectRoot ?? workspaceProjectRoot();
      if ((!this.dtdLooked || (this.needsDtd && !this.dtdUri)) && projectRoot) {
        this.dtdLooked = true;
        this.dtdUri = chooseDtd(await this.server.listDtds(), projectRoot)?.wsUri;
      }
      if (this.needsDtd && !this.dtdUri) {
        view.webview.html = this.message(
          `The ${this.title} works with the Dart tooling daemon of the Flutter extension (Dart-Code), which was not found for this workspace. Open a Dart file so Dart-Code starts, then reopen this view.`,
        );
        this.dtdLooked = false;
        return;
      }
      const info = await this.server.start(this.dtdUri);
      const theme = vscode.window.activeColorTheme.kind === vscode.ColorThemeKind.Light || vscode.window.activeColorTheme.kind === vscode.ColorThemeKind.HighContrastLight ? 'light' : 'dark';
      const url = devToolsPageUrl(info, { page: this.page, vmServiceUri: this.needsApp ? vmServiceUri : undefined, dtdUri: this.dtdUri, theme });
      // Remote windows: forward the port.
      const external = (await vscode.env.asExternalUri(vscode.Uri.parse(url))).toString(true);
      view.webview.html = this.frame(external, info.port);
    } catch (error) {
      this.logger.error(`${this.title} unavailable`, error);
      view.webview.html = this.message(`${this.title} is unavailable: ${describeError(error)}. The Dart-Code commands (Open DevTools) still work.`);
    }
  }

  private frame(url: string, port: number): string {
    const origin = new URL(url).origin;
    return `<!DOCTYPE html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src ${origin} http://127.0.0.1:${port} http://localhost:${port}; style-src 'unsafe-inline';">
<style>html,body{margin:0;padding:0;height:100%;overflow:hidden}iframe{border:0;width:100%;height:100%}</style>
</head><body><iframe src="${url}" title="${this.title}" allow="clipboard-read; clipboard-write"></iframe></body></html>`;
  }

  private message(text: string): string {
    return `<!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';">
<style>body{font-family:var(--vscode-font-family);color:var(--vscode-descriptionForeground);padding:8px 12px}</style></head>
<body>${text.replace(/</g, '&lt;')}</body></html>`;
  }

  dispose(): void {
    this.subscription.dispose();
  }
}
