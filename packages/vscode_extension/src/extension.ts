import * as path from 'path';
import * as vscode from 'vscode';
import { CodeEngine } from './core/engine/codeEngine';
import { TreeNode } from './core/runtime/protocol';
import { createLogger, VsCodeInteraction } from './vscode/adapters';
import { registerAgentSupport } from './vscode/agents';
import { ComponentErrorPresenter, ComponentLensProvider, registerComponentCommands } from './vscode/components';
import { DevToolsServer } from './core/devtools/devtools';
import { DevToolsPageView } from './vscode/views/devToolsView';
import { registerOfficialToolCommands } from './vscode/officialTools';
import { SourceSessionController } from './vscode/sourceSession';
import { DependenciesView, DependencyService } from './vscode/dependencies';
import { registerCommands } from './vscode/commands';
import { findProjectRoot, resolveToolchain } from './vscode/environment';
import { DesignLauncher } from './vscode/launcher';
import { registerLaunchDiagnostics } from './vscode/launchDiagnostics';
import { SessionManager } from './vscode/sessionManager';
import { PaletteProvider } from './vscode/views/paletteView';
import { AssetsProvider } from './vscode/views/assetsView';
import { ThemePanel } from './vscode/views/themePanel';
import { PropertiesViewProvider } from './vscode/views/propertiesView';
import { SessionStatus } from './vscode/views/sessionView';
import { WidgetTreeProvider } from './vscode/views/widgetTreeView';

/**
 * Composition root: the only place that knows concrete implementations.
 * Everything else depends on the abstractions in `core/`.
 */
/** Surface returned from activate() for integration tests and other extensions. */
export interface FlutterDesignerApi {
  sessions: SessionManager;
  palette: PaletteProvider;
  tree: WidgetTreeProvider;
  dependencies: DependencyService;
}

export function activate(context: vscode.ExtensionContext): FlutterDesignerApi {
  const log = vscode.window.createOutputChannel('Flutter Designer', { log: true });
  const logger = createLogger(log);
  let properties: PropertiesViewProvider | undefined;
  const ui = new VsCodeInteraction(() => properties?.focus());
  const sessions = new SessionManager(context, logger, ui);
  const launcher = new DesignLauncher(context, sessions, logger);

  const engineForWorkspace = async (): Promise<CodeEngine | undefined> => {
    const root = findProjectRoot(vscode.window.activeTextEditor?.document.uri);
    return root ? sessions.engineFor(root) : undefined;
  };

  // Palette previews: rendered by the running app on hover, cached per session.
  const previewCache = new Map<string, string | null>();
  const palettePreview = async (id: string): Promise<string | undefined> => {
    const session = sessions.session;
    if (!session || !session.runtime.capabilities.has('palettePreviews')) return undefined;
    if (previewCache.has(id)) return previewCache.get(id) ?? undefined;
    const shot = await session.runtime.renderPreview(id, 240);
    previewCache.set(id, shot.png ?? null);
    return shot.png ?? undefined;
  };
  const palette = new PaletteProvider(engineForWorkspace, logger, palettePreview);
  const assets = new AssetsProvider(engineForWorkspace, logger);
  const themePanel = new ThemePanel(logger);
  const tree = new WidgetTreeProvider(logger);
  const status = new SessionStatus();
  properties = new PropertiesViewProvider(context.extensionUri, logger, async (slot) => {
    const session = sessions.session;
    if (!session) return;
    const { widgets } = await session.engine.palette();
    const picked = await vscode.window.showQuickPick(
      widgets.map((w) => ({ label: w.displayName, description: `${w.group} › ${w.category}`, id: w.id })),
      { title: `Insert into ${slot}`, matchOnDescription: true },
    );
    if (picked) await session.insertIntoSelected(picked.id, slot);
  });

  // Keep the designer aligned with the pubspec: pub get when needed, then
  // re-analysis of every dependency (palette, state, reactivity).
  const dependencies = new DependencyService(sessions, logger);
  const dependenciesView = new DependenciesView(dependencies);
  const componentLenses = new ComponentLensProvider(sessions, logger);
  // Official tools by composition (ADR 0013): DevTools pages of the user's SDK.
  const devTools = new DevToolsServer(resolveToolchain().dartExecutable, logger);
  const inspectorView = new DevToolsPageView('flutterDesigner.inspector', 'inspector', 'Flutter Inspector', true, false, true, devTools, sessions, logger);
  const sidebarView = new DevToolsPageView('flutterDesigner.flutterSidebar', 'editorSidebar', 'Flutter Sidebar', false, true, false, devTools, sessions, logger);
  // A package added or removed (pub get done, engine refreshed): new widgets
  // in the palette, new possibilities for components (§33/§63).
  dependencies.onDidChange(() => {
    void palette.refresh();
    componentLenses.refresh();
  });
  const treeView = vscode.window.createTreeView<TreeNode>('flutterDesigner.widgetTree', {
    treeDataProvider: tree,
    dragAndDropController: tree,
    showCollapseAll: true,
    canSelectMany: true,
  });
  const paletteView = vscode.window.createTreeView('flutterDesigner.palette', {
    treeDataProvider: palette,
    dragAndDropController: palette,
    showCollapseAll: true,
  });

  context.subscriptions.push(
    log,
    sessions,
    status,
    treeView,
    paletteView,
    tree.attachView(treeView),
    vscode.window.registerTreeDataProvider('flutterDesigner.session', status),
    vscode.window.registerTreeDataProvider('flutterDesigner.assets', assets),
    dependencies,
    dependenciesView,
    vscode.window.registerTreeDataProvider('flutterDesigner.dependencies', dependenciesView),
    vscode.commands.registerCommand('flutterDesigner.refreshDependencies', () => dependenciesView.refresh()),
    vscode.commands.registerCommand('flutterDesigner.showTheme', async () => {
      const session = sessions.session;
      if (!session) return void vscode.window.showWarningMessage('Start a design session first.');
      await themePanel.show(session);
    }),
    vscode.commands.registerCommand('flutterDesigner.refreshPalettePreviews', async () => {
      const session = sessions.session;
      if (!session) return;
      const result = await session.engine.generatePreviews();
      await session.hotReload();
      previewCache.clear();
      logger.info(`Palette previews: ${result.count} (dropped: ${result.dropped.join(', ') || 'none'})`);
      void palette.refresh();
    }),
    vscode.commands.registerCommand('flutterDesigner.insertAsset', async (item?: { path: string }) => {
      const session = sessions.session;
      if (!session || !item) return;
      await session.insertSourceIntoSelected(`Image.asset('${item.path.replace(/'/g, "\'")}')`);
    }),
    vscode.window.registerWebviewViewProvider(PropertiesViewProvider.viewId, properties, { webviewOptions: { retainContextWhenHidden: true } }),
    ...registerCommands({ sessions, launcher, palette, properties, log, logger }),
    ...registerAgentSupport(context, sessions, logger),
    ...registerComponentCommands(context, launcher, sessions, logger),
    vscode.languages.registerCodeLensProvider({ language: 'dart', scheme: 'file' }, componentLenses),
    devTools,
    inspectorView,
    vscode.window.registerWebviewViewProvider(inspectorView.viewId, inspectorView, { webviewOptions: { retainContextWhenHidden: true } }),
    sidebarView,
    vscode.window.registerWebviewViewProvider(sidebarView.viewId, sidebarView, { webviewOptions: { retainContextWhenHidden: true } }),
    ...registerOfficialToolCommands(sessions, logger),
    new ComponentErrorPresenter(sessions, logger, () => log.show(true), async (file, name, environment) => {
      await launcher.startComponentSession({ file, name, environment }, 'design');
    }),
    registerLaunchDiagnostics(logger),
  );

  sessions.onDidChangeState((state) => status.setState(state));
  // No app connected: the properties panel and tree follow the editor cursor.
  const sourceSessions = new SourceSessionController(sessions, ui, logger);
  context.subscriptions.push(sourceSessions);
  sourceSessions.onDidChangeSession((session) => {
    if (sessions.session) return;
    tree.setSession(session);
    properties?.setSession(session);
  });
  sessions.onDidChangeSession((session) => {
    previewCache.clear();
    tree.setSession(session);
    status.setSession(session);
    properties?.setSession(session);
    if (session) {
      session.onDidChangeTree((t) => (treeView.message = t ? undefined : 'Widget tree unavailable'));
      session.onDidEdit(() => void palette.refresh());
    }
  });

  // Keep the engine's view of the project fresh (registry, pubspec changes).
  let pending = new Set<string>();
  let timer: NodeJS.Timeout | undefined;
  const watcher = vscode.workspace.createFileSystemWatcher('**/{*.dart,pubspec.yaml,flutter_designer.yaml,analysis_options.yaml,package_config.json}');
  const onChange = (uri: vscode.Uri) => {
    if (uri.fsPath.includes(`${path.sep}build${path.sep}`)) return;
    pending.add(uri.fsPath);
    if (timer) clearTimeout(timer);
    timer = setTimeout(async () => {
      const files = [...pending];
      pending = new Set();
      const root = findProjectRoot(vscode.Uri.file(files[0]));
      if (!root) return;
      try {
        await (await sessions.engineFor(root)).filesChanged(files);
        const resolved = files.some((f) => path.basename(f) === 'package_config.json');
        if (resolved || files.some((f) => !f.includes('.dart_tool'))) {
          void palette.refresh();
          componentLenses.refresh();
        }
        if (files.some((f) => f.endsWith('pubspec.yaml'))) assets.refresh();
      } catch (error) {
        logger.warn(`filesChanged failed: ${error}`);
      }
    }, 400);
  };
  watcher.onDidChange(onChange);
  watcher.onDidCreate(onChange);
  watcher.onDidDelete(onChange);
  context.subscriptions.push(watcher);

  logger.info('Flutter Designer activated.');
  return { sessions, palette, tree, dependencies };
}

export function deactivate(): void {
  // Disposables registered on the context are cleaned up by VS Code.
}
