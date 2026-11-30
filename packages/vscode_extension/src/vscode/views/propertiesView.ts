import * as crypto from 'crypto';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';
import { Logger, describeError } from '../../core/logger';
import { StateActionInfo } from '../../core/engine/codeEngine';
import { DesignSession, SelectionState } from '../../core/session/designSession';
import { resolveToolchain } from '../environment';

/** Messages from the webview. */
type FromWebview =
  | { type: 'ready' }
  | { type: 'setProperty'; name: string; path?: string[]; value: Record<string, unknown>; overwriteExpression?: boolean }
  | { type: 'removeProperty'; name: string; path?: string[] }
  | { type: 'openSource'; offset?: number }
  | { type: 'selectSource'; line: number; column: number }
  | { type: 'insertIntoSlot'; slot: string }
  | { type: 'createHandler'; event: string }
  | { type: 'goToHandler'; event: string; offset?: number }
  | { type: 'requestIcons'; className: 'Icons' | 'CupertinoIcons' }
  | { type: 'requestAssets' }
  | { type: 'eventAction'; event: string }
  | { type: 'bind'; name: string; path?: string[] }
  | { type: 'convert' }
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
  private previewTimer: NodeJS.Timeout | undefined;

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
        session.onDidChangeSelection((s) => {
          this.post({ type: 'selection', state: this.serialize(s) });
          this.schedulePreview();
        }),
        session.onDidEdit(() => this.schedulePreview(400)),
        session.onBusy((busy) => this.post({ type: 'busy', value: busy })),
      );
    }
    this.post({ type: 'selection', state: session ? this.serialize(session.selection) : null, connected: !!session });
  }

  focus(): void {
    this.view?.show(false);
    this.post({ type: 'focusPrimary' });
  }

  /** Live preview: the selected widget rendered by Flutter (debounced). */
  private schedulePreview(delay = 150): void {
    if (this.previewTimer) clearTimeout(this.previewTimer);
    this.previewTimer = setTimeout(async () => {
      const id = this.session?.selection?.node.id;
      const png = await this.session?.previewSelection(360);
      if (id && id === this.session?.selection?.node.id) this.post({ type: 'preview', id, png: png ?? null });
    }, delay);
  }

  private serialize(state: SelectionState | undefined) {
    if (!state) return null;
    return { node: state.node, description: state.description ?? null, error: state.error ?? null, path: state.path };
  }

  private post(message: unknown): void {
    void this.view?.webview.postMessage(message);
  }

  private fontRoots(): { material?: vscode.Uri; pubCache: vscode.Uri } {
    const flutterRoot = resolveToolchain().flutterRoot;
    const material = flutterRoot ? path.join(flutterRoot, 'bin', 'cache', 'artifacts', 'material_fonts', 'materialicons-regular.otf') : undefined;
    const pubCache =
      process.env.PUB_CACHE ??
      (process.platform === 'win32' ? path.join(process.env.LOCALAPPDATA ?? '', 'Pub', 'Cache') : path.join(os.homedir(), '.pub-cache'));
    return { material: material && fs.existsSync(material) ? vscode.Uri.file(material) : undefined, pubCache: vscode.Uri.file(pubCache) };
  }

  resolveWebviewView(view: vscode.WebviewView): void {
    this.view = view;
    const media = vscode.Uri.joinPath(this.extensionUri, 'media');
    const script = vscode.Uri.joinPath(this.extensionUri, 'out', 'webview', 'properties.js');
    const fonts = this.fontRoots();
    view.webview.options = {
      enableScripts: true,
      localResourceRoots: [
        media,
        vscode.Uri.joinPath(this.extensionUri, 'out', 'webview'),
        ...(fonts.material ? [vscode.Uri.file(path.dirname(fonts.material.fsPath))] : []),
        // Icon fonts shipped by packages (e.g. cupertino_icons).
        fonts.pubCache,
        ...(vscode.workspace.workspaceFolders ?? []).map((f) => f.uri),
      ],
    };
    const nonce = crypto.randomBytes(16).toString('base64');
    const csp = [
      "default-src 'none'",
      `style-src ${view.webview.cspSource}`,
      `font-src ${view.webview.cspSource}`,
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
<div id="picker" hidden></div>
<script nonce="${nonce}" src="${view.webview.asWebviewUri(script)}"></script>
</body>
</html>`;
    view.webview.onDidReceiveMessage((message: FromWebview) => void this.handle(message));
    view.onDidChangeVisibility(() => {
      if (view.visible) {
        this.post({ type: 'selection', state: this.serialize(this.session?.selection), connected: !!this.session });
        this.schedulePreview();
      }
    });
  }

  private async handle(message: FromWebview): Promise<void> {
    const session = this.session;
    if (message.type === 'ready') {
      this.post({ type: 'selection', state: this.serialize(session?.selection), connected: !!session });
      this.schedulePreview();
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
          await session.setProperty(message.name, message.value, { overwriteExpression: message.overwriteExpression, path: message.path });
          break;
        case 'removeProperty':
          await session.removeProperty(message.name, message.path ?? []);
          break;
        case 'createHandler':
          await session.createEventHandler(message.event);
          break;
        case 'goToHandler':
          if (!(await session.goToHandler(message.event)) && message.offset !== undefined) await this.openAtOffset(message.offset);
          break;
        case 'openSource':
          await this.openAtOffset(message.offset);
          break;
        case 'selectSource': {
          const s = session.selection;
          if (!s?.node.location) return;
          await session.select({ file: s.node.location.file, line: message.line, column: message.column });
          break;
        }
        case 'insertIntoSlot':
          await this.pickWidgetForSlot(message.slot);
          break;
        case 'requestIcons': {
          const icons = await session.engine.icons(message.className);
          const cupertino =
            message.className === 'CupertinoIcons'
              ? ((await session.engine.projectInfo()).iconFonts?.CupertinoIcons as string | undefined)
              : undefined;
          const font = message.className === 'Icons' ? this.fontRoots().material : cupertino ? vscode.Uri.file(cupertino) : undefined;
          this.post({
            type: 'icons',
            className: message.className,
            icons,
            fontUri: font ? this.view?.webview.asWebviewUri(font).toString() : null,
          });
          break;
        }
        case 'convert':
          await vscode.commands.executeCommand('flutterDesigner.convertWidget');
          break;
        case 'eventAction':
          await this.pickEventAction(session, message.event);
          break;
        case 'bind':
          await this.pickBinding(session, message.name, message.path ?? []);
          break;
        case 'requestAssets': {
          const info = await session.engine.projectInfo();
          const root: string = info.root;
          this.post({
            type: 'assets',
            assets: (info.assets as string[]).map((asset) => ({
              path: asset,
              uri: /\.(png|jpe?g|gif|webp|bmp|svg)$/i.test(asset)
                ? this.view?.webview.asWebviewUri(vscode.Uri.file(path.join(root, asset))).toString()
                : null,
            })),
          });
          break;
        }
      }
    } catch (error) {
      this.logger.warn(describeError(error));
      void vscode.window.showErrorMessage(describeError(error));
    }
  }

  /**
   * Data binding (§20): values in scope of the property's type — locals,
   * State fields, widget fields, provider / bloc / Riverpod state — or a
   * free Dart expression. Listed by the engine, validated on apply.
   */
  private async pickBinding(session: DesignSession, name: string, path: string[]): Promise<void> {
    const property = [...path, name].join('.');
    const { type, candidates } = await session.bindingCandidates(name, path);
    type Item = vscode.QuickPickItem & { candidate?: string; expression?: boolean };
    const items: Item[] = [];
    let group: string | undefined;
    for (const c of candidates) {
      if (c.group !== group) {
        group = c.group;
        items.push({ label: group, kind: vscode.QuickPickItemKind.Separator });
      }
      const details = [
        c.wrapsWith ? `wraps the widget in ${c.wrapsWith}` : undefined,
        c.reactive ? undefined : 'does not rebuild when it changes',
        c.note && !c.wrapsWith ? c.note : undefined,
      ].filter(Boolean);
      items.push({
        label: `${c.reactive ? '$(sync)' : '$(circle-slash)'} ${c.label}`,
        description: c.expression !== c.label ? c.expression : c.type,
        detail: details.length ? details.join(' · ') : undefined,
        candidate: c.id,
      });
    }
    items.push({ label: 'Other', kind: vscode.QuickPickItemKind.Separator });
    items.push({ label: '$(code) Dart expression…', description: `any expression of type ${type}`, expression: true });
    const picked = await vscode.window.showQuickPick(items, {
      title: `Bind ${property} (${type})`,
      placeHolder: candidates.length ? 'Values in scope at this widget' : 'No value of this type in scope — type an expression',
      matchOnDescription: true,
    });
    if (!picked) return;
    if (picked.expression) {
      const source = await vscode.window.showInputBox({ prompt: `Dart expression for ${property} (${type})` });
      if (source) await session.setProperty(name, { kind: 'expression', source }, { path });
      return;
    }
    if (picked.candidate) await session.bindProperty(name, picked.candidate, path);
  }

  /** "Select Action" for an event: generates plain Flutter code (§31/§33). */
  private async pickEventAction(session: DesignSession, event: string): Promise<void> {
    type Item = vscode.QuickPickItem & { id?: string; state?: StateActionInfo };
    const stateActions = await session.stateActions().catch((error) => {
      this.logger.warn(`State actions unavailable: ${describeError(error)}`);
      return [] as StateActionInfo[];
    });
    const items: Item[] = [
      { label: 'Navigation & UI', kind: vscode.QuickPickItemKind.Separator },
      { label: '$(arrow-right) Navigate to widget…', id: 'navigate', description: 'Navigator.push(MaterialPageRoute(…))' },
      { label: '$(link) Navigate to route…', id: 'route', description: "pushNamed('/x') or go_router context.go('/x')" },
      { label: '$(comment) Show SnackBar', id: 'snackbar', description: 'ScaffoldMessenger.showSnackBar' },
      { label: '$(window) Show dialog', id: 'dialog', description: 'showDialog(AlertDialog)' },
      { label: '$(arrow-left) Go back', id: 'pop', description: 'Navigator.pop()' },
      { label: '$(symbol-method) Create handler method', id: 'method', description: 'void _onX() {}' },
    ];
    let group: string | undefined;
    for (const action of stateActions) {
      if (action.group !== group) {
        group = action.group;
        items.push({ label: group, kind: vscode.QuickPickItemKind.Separator });
      }
      items.push({ label: `$(symbol-event) ${action.label}`, description: action.code, state: action });
    }
    const choice = await vscode.window.showQuickPick(items, { title: `${event}: choose an action`, matchOnDescription: true });
    if (!choice) return;
    if (choice.state) {
      const args: Record<string, string> = {};
      for (const argument of choice.state.arguments) {
        const value = await vscode.window.showInputBox({
          prompt: `${choice.state.label}: ${argument.name} (${argument.type})`,
          placeHolder: 'Dart expression',
        });
        if (value === undefined) return;
        args[argument.name] = value;
      }
      await session.setEventAction(event, { kind: 'state', id: choice.state.id, arguments: args, label: choice.state.label });
      return;
    }
    if (choice.id === 'method') {
      await session.createEventHandler(event);
      return;
    }
    if (choice.id === 'route') {
      const { routes, usesGoRouter } = await session.engine.routes();
      const items = routes.map((r) => ({
        label: r.path,
        description: r.kind === 'goRouter' ? `go_router${r.name ? ` (${r.name})` : ''}` : 'named route',
        detail: `${r.file}:${r.line}`,
        route: r,
      }));
      const picked = await vscode.window.showQuickPick([...items, { label: '$(edit) Other route…', description: '', detail: '', route: undefined }], {
        title: routes.length ? 'Routes declared by the app' : 'No routes found — type one',
      });
      if (!picked) return;
      const path = picked.route?.path ?? (await vscode.window.showInputBox({ prompt: 'Route path', value: '/' }));
      if (!path) return;
      const goRouter = picked.route ? picked.route.kind === 'goRouter' : usesGoRouter;
      await session.setEventAction(event, goRouter ? { kind: 'goRoute', route: path } : { kind: 'navigateNamed', route: path });
      return;
    }
    const action: Record<string, unknown> = { kind: choice.id! };
    if (choice.id === 'navigate') {
      const { widgets } = await session.engine.palette();
      const screens = widgets.filter((w) => w.group === 'Project' && w.requiredInputs.length === 0);
      const target = await vscode.window.showQuickPick(
        screens.map((w) => ({ label: w.displayName, description: w.category, id: w.id })),
        { title: 'Navigate to which widget?' },
      );
      if (!target) return;
      action.widget = target.id;
    }
    if (choice.id === 'snackbar' || choice.id === 'dialog') {
      if (choice.id === 'dialog') {
        const title = await vscode.window.showInputBox({ prompt: 'Dialog title', value: 'Confirmar' });
        if (title === undefined) return;
        action.title = title;
      }
      const message = await vscode.window.showInputBox({ prompt: 'Message', value: choice.id === 'snackbar' ? 'Salvo!' : 'Deseja continuar?' });
      if (message === undefined) return;
      action.message = message;
    }
    await session.setEventAction(event, action);
  }

  private async openAtOffset(offset?: number): Promise<void> {
    const s = this.session?.selection;
    if (!s) return;
    const document = await vscode.workspace.openTextDocument(vscode.Uri.file(s.path));
    const position =
      offset !== undefined ? document.positionAt(offset) : new vscode.Position(s.node.location!.line - 1, s.node.location!.column - 1);
    await vscode.window.showTextDocument(document, { selection: new vscode.Range(position, position), viewColumn: vscode.ViewColumn.One });
  }
}
