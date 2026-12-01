import * as path from 'path';
import * as vscode from 'vscode';
import {
  ComponentInfo,
  ComponentLaunchMode,
  ComponentRequirementInfo,
  HostEnvironmentId,
  declarationLine,
  describeRequirements,
  isRunnable,
  orderByRecent,
  pushRecent,
} from '../core/components/components';
import { Disposable } from '../core/events';
import { Logger, describeError } from '../core/logger';
import { ComponentErrorEvent } from '../core/runtime/protocol';
import { DesignSession } from '../core/session/designSession';
import { findProjectRoot } from './environment';
import { DesignLauncher } from './launcher';
import { SessionManager } from './sessionManager';

const RECENTS_KEY = 'flutterDesigner.recentComponents';

const MODES: { mode: ComponentLaunchMode; command: string; title: string; tooltip: string }[] = [
  { mode: 'preview', command: 'flutterDesigner.previewComponent', title: '▶ Preview', tooltip: 'Run this widget alone (Component Session)' },
  { mode: 'design', command: 'flutterDesigner.designComponent', title: '✎ Design', tooltip: 'Run this widget alone and open it in DESIGN mode' },
  { mode: 'debug', command: 'flutterDesigner.debugComponent', title: '🐞 Debug', tooltip: 'Run this widget alone with the debugger in front' },
];

/** Writes official @Preview variations (Flutter's Widget Preview shows them). */
const PREVIEW_LENS = { command: 'flutterDesigner.addComponentPreview', title: '⊕ @Preview', tooltip: 'Add an official @Preview (light/dark, sizes, text scale) for Flutter’s Widget Preview' };

/** `▶ Preview  ✎ Design  🐞 Debug` above every component class (§14). */
export class ComponentLensProvider implements vscode.CodeLensProvider {
  private readonly changed = new vscode.EventEmitter<void>();
  readonly onDidChangeCodeLenses = this.changed.event;

  constructor(
    private readonly sessions: SessionManager,
    private readonly logger: Logger,
  ) {}

  /** The index changed (a file was saved / the engine refreshed). */
  refresh(): void {
    this.changed.fire();
  }

  async provideCodeLenses(document: vscode.TextDocument): Promise<vscode.CodeLens[]> {
    if (!vscode.workspace.getConfiguration('flutterDesigner').get<boolean>('componentLens', true)) return [];
    const root = findProjectRoot(document.uri);
    if (!root || !isInside(document.uri.fsPath, path.join(root, 'lib'))) return [];
    let components: ComponentInfo[];
    try {
      const engine = await this.sessions.engineFor(root);
      components = (await engine.components({ file: document.uri.fsPath })).filter((c) => isRunnable(c.kind));
    } catch (error) {
      this.logger.warn(`Component lenses unavailable: ${describeError(error)}`);
      return [];
    }
    const lenses: vscode.CodeLens[] = [];
    for (const component of components) {
      // Position from the live text (unsaved edits move lines).
      const line = declarationLine(document.getText(), component.name) ?? component.line - 1;
      const range = new vscode.Range(line, 0, line, 0);
      const hint = component.previewable ? '' : ` (needs values: ${(component.missing ?? []).join(', ')})`;
      for (const m of MODES) {
        lenses.push(
          new vscode.CodeLens(range, {
            title: m.title,
            tooltip: m.tooltip + hint,
            command: m.command,
            arguments: [{ file: document.uri.fsPath, name: component.name }],
          }),
        );
      }
      if (component.kind !== 'preview') {
        lenses.push(new vscode.CodeLens(range, { ...PREVIEW_LENS, arguments: [{ file: document.uri.fsPath, name: component.name }] }));
      }
    }
    return lenses;
  }
}

function isInside(file: string, dir: string): boolean {
  const relative = path.relative(dir, file);
  return !!relative && !relative.startsWith('..') && !path.isAbsolute(relative);
}

/**
 * Commands of the Component Designer: run/design/debug a component (from a
 * CodeLens or a searchable picker with recents, §9/§51) and pick a scenario.
 */
export function registerComponentCommands(
  context: vscode.ExtensionContext,
  launcher: DesignLauncher,
  sessions: SessionManager,
  logger: Logger,
): vscode.Disposable[] {
  const recents = (): string[] => context.workspaceState.get<string[]>(RECENTS_KEY, []);

  const pick = async (title: string): Promise<ComponentInfo | undefined> => {
    const root = findProjectRoot(vscode.window.activeTextEditor?.document.uri) ?? firstProjectRoot();
    if (!root) throw new Error('Open a Flutter project (a folder with pubspec.yaml) first.');
    const engine = await sessions.engineFor(root);
    const components = orderByRecent((await engine.components()).filter((c) => isRunnable(c.kind)), recents());
    const recent = new Set(recents());
    const item = await vscode.window.showQuickPick(
      components.map((c) => ({
        label: `${recent.has(c.id) ? '$(history) ' : ''}${c.name}`,
        description: `${c.kind} · ${c.package}${c.previewable ? '' : ' · needs values'}`,
        detail: `${path.relative(root, c.file).replace(/\\/g, '/')}:${c.line}${c.supertypes.length ? ` · extends ${c.supertypes.join(' → ')}` : ''}`,
        component: c,
      })),
      { title, placeHolder: 'Search components by name, package, file or kind', matchOnDescription: true, matchOnDetail: true },
    );
    return item?.component;
  };

  const run = async (mode: ComponentLaunchMode, target?: { file: string; name: string }, scenario?: string): Promise<void> => {
    try {
      let chosen = target;
      let id: string | undefined;
      if (!chosen) {
        const c = await pick(`Flutter Designer: ${mode} a component`);
        if (!c) return;
        chosen = { file: c.file, name: c.name };
        id = c.id;
      }
      const host = await launcher.startComponentSession({ file: chosen.file, name: chosen.name, scenario }, mode);
      if (host?.ok) {
        await context.workspaceState.update(RECENTS_KEY, pushRecent(recents(), id ?? `project:${chosen.name}`));
      }
    } catch (error) {
      void vscode.window.showErrorMessage(describeError(error));
      logger.error('Component session failed', error);
    }
  };

  return [
    vscode.commands.registerCommand('flutterDesigner.previewComponent', (t?: { file: string; name: string }) => run('preview', t)),
    vscode.commands.registerCommand('flutterDesigner.designComponent', (t?: { file: string; name: string }) => run('design', t)),
    vscode.commands.registerCommand('flutterDesigner.debugComponent', (t?: { file: string; name: string }) => run('debug', t)),
    vscode.commands.registerCommand('flutterDesigner.runComponentInEnvironment', async () => {
      try {
        const c = await pick('Flutter Designer: run a component in an environment');
        if (!c) return;
        const env = await vscode.window.showQuickPick(
          [
            { label: 'auto', description: "deduced: the app's context when the component reads dependencies, else its design system" },
            { label: 'app', description: "Application Context: your app's main() runs; the component is shown over its navigator" },
            { label: 'material', description: 'MaterialApp + Scaffold' },
            { label: 'cupertino', description: 'CupertinoApp + CupertinoPageScaffold' },
            { label: 'minimal', description: 'WidgetsApp only' },
          ],
          { title: `${c.name}: environment` },
        );
        if (!env) return;
        const host = await launcher.startComponentSession({ file: c.file, name: c.name, environment: env.label as HostEnvironmentId }, 'design');
        if (host?.ok) await context.workspaceState.update(RECENTS_KEY, pushRecent(recents(), c.id));
      } catch (error) {
        void vscode.window.showErrorMessage(describeError(error));
      }
    }),
    vscode.commands.registerCommand('flutterDesigner.runComponentScenario', async () => {
      try {
        const c = await pick('Flutter Designer: run a component scenario');
        if (!c) return;
        const engine = await sessions.engineFor(findProjectRoot(vscode.Uri.file(c.file))!);
        const host = await engine.componentHost({ file: c.file, name: c.name });
        const scenario = await vscode.window.showQuickPick(
          host.scenarios.map((s) => ({ label: s.name, description: s.preview ? `@Preview ${s.preview.function}()` : s.arguments ? 'flutter_designer.yaml' : 'generated values' })),
          { title: `${c.name}: scenario` },
        );
        if (scenario) await run('design', { file: c.file, name: c.name }, scenario.label);
      } catch (error) {
        void vscode.window.showErrorMessage(describeError(error));
      }
    }),
  ];
}

function firstProjectRoot(): string | undefined {
  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    const root = findProjectRoot(folder.uri);
    if (root) return root;
  }
  return undefined;
}

/**
 * Shows the errors of a Component Session (§36/§37) with what the component
 * needs (§29) and the actions: details (stack trace), open the source, hot
 * restart. Repeated identical errors (every frame) are shown once.
 */
export class ComponentErrorPresenter implements vscode.Disposable {
  private subscription: Disposable | undefined;
  private readonly sessionSubscription: Disposable;
  private last: { message: string; at: number } | undefined;

  constructor(
    private readonly sessions: SessionManager,
    private readonly logger: Logger,
    private readonly showLog: () => void,
    /** Runs the component again in another environment. */
    private readonly rerun: (file: string, name: string, environment: HostEnvironmentId) => Promise<void>,
  ) {
    this.sessionSubscription = sessions.onDidChangeSession((s) => this.attach(s));
  }

  private attach(session: DesignSession | undefined): void {
    this.subscription?.dispose();
    this.subscription = session?.runtime.onComponentError((e) => void this.present(e));
  }

  private async present(error: ComponentErrorEvent): Promise<void> {
    const now = Date.now();
    if (this.last && this.last.message === error.message && now - this.last.at < 10000) return;
    this.last = { message: error.message, at: now };
    const launch = this.sessions.debugSession?.configuration.flutterDesignerComponent as
      | { file?: string; environment?: string; mode?: ComponentLaunchMode; requirements?: ComponentRequirementInfo[] }
      | undefined;
    const needs = describeRequirements(error.component, launch?.requirements ?? []);
    this.logger.error(`${error.component} failed: ${error.message}${needs ? `\n${needs}` : ''}${error.stack ? `\n${error.stack}` : ''}`);
    const firstLine = error.message.split('\n').find((l) => l.trim()) ?? error.message;
    // Dependencies missing in an isolated host: the app's own context has them.
    const offerApp = launch?.file && launch.environment !== 'app';
    const actions = ['Show Details', 'Open Source', 'Hot Restart', ...(offerApp ? ['Retry in App Context'] : [])];
    const choice = await vscode.window.showErrorMessage(`${error.component}: ${firstLine}${needs ? ` — ${needs}` : ''}`, ...actions);
    if (choice === 'Retry in App Context' && launch?.file) {
      await vscode.debug.stopDebugging(this.sessions.debugSession);
      await this.rerun(launch.file, error.component, 'app');
      return;
    }
    if (choice === 'Show Details') this.showLog();
    if (choice === 'Open Source' && launch?.file) {
      const document = await vscode.workspace.openTextDocument(launch.file);
      const line = declarationLine(document.getText(), error.component) ?? 0;
      await vscode.window.showTextDocument(document, { selection: new vscode.Range(line, 0, line, 0) });
    }
    if (choice === 'Hot Restart') await vscode.commands.executeCommand('flutter.hotRestart');
  }

  dispose(): void {
    this.subscription?.dispose();
    this.sessionSubscription.dispose();
  }
}
