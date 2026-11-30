import { spawn } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';
import { changedProfiles, dependencyState, PackageProfile, profileSummary } from '../core/project/dependencySync';
import { Logger, describeError } from '../core/logger';
import { findProjectRoot, resolveToolchain } from './environment';
import { SessionManager } from './sessionManager';

/**
 * Keeps the designer aligned with the pubspec, with no user action:
 * a dependency added (by the user or an agent) is resolved with
 * `flutter pub get` when nobody else did it, the engine re-analyzes it
 * (widgets, state APIs, reactivity, context values — see the engine's
 * `packages`), and the user is told what was learned.
 */
export class DependencyService implements vscode.Disposable {
  private readonly disposables: vscode.Disposable[] = [];
  private readonly timers = new Map<string, NodeJS.Timeout>();
  private readonly running = new Set<string>();
  private readonly profiles = new Map<string, PackageProfile[]>();
  private readonly changedEmitter = new vscode.EventEmitter<void>();
  readonly onDidChange = this.changedEmitter.event;

  constructor(
    private readonly sessions: SessionManager,
    private readonly logger: Logger,
  ) {
    const watcher = vscode.workspace.createFileSystemWatcher('**/{pubspec.yaml,package_config.json}');
    const onChange = (uri: vscode.Uri) => {
      if (uri.fsPath.includes(`${path.sep}build${path.sep}`)) return;
      const root = findProjectRoot(uri);
      if (!root) return;
      // pubspec edits: give Dart-Code's own pub get a few seconds first.
      this.schedule(root, path.basename(uri.fsPath) === 'pubspec.yaml' ? 4000 : 800);
    };
    this.disposables.push(watcher, watcher.onDidChange(onChange), watcher.onDidCreate(onChange), this.changedEmitter);
  }

  /** Projects of the workspace, analyzed lazily. */
  projects(): string[] {
    return (vscode.workspace.workspaceFolders ?? [])
      .map((f) => f.uri.fsPath)
      .filter((root) => fs.existsSync(path.join(root, 'pubspec.yaml')));
  }

  profilesOf(root: string): PackageProfile[] | undefined {
    return this.profiles.get(root);
  }

  /** First look at a project (activation / view opened): sync, then profile. */
  async ensure(root: string): Promise<void> {
    if (this.profiles.has(root) || this.running.has(root)) return;
    await this.sync(root, false);
  }

  private schedule(root: string, delay: number): void {
    const previous = this.timers.get(root);
    if (previous) clearTimeout(previous);
    this.timers.set(
      root,
      setTimeout(() => {
        this.timers.delete(root);
        void this.sync(root, true);
      }, delay),
    );
  }

  /** Resolves dependencies if needed, then re-reads what the engine learned. */
  async sync(root: string, notify: boolean): Promise<void> {
    if (this.running.has(root)) return;
    this.running.add(root);
    try {
      const state = dependencyState(root);
      if (state.status === 'stale') {
        if (vscode.workspace.getConfiguration('flutterDesigner').get<boolean>('autoPubGet', true)) {
          this.logger.info(`Dependencies of ${path.basename(root)} need resolving (${state.reason}): flutter pub get`);
          try {
            await this.pubGet(root);
          } catch (error) {
            // Still profile what is resolved; the log says what failed.
            this.logger.warn(describeError(error));
          }
        } else {
          this.logger.info(`Dependencies of ${path.basename(root)} need resolving (${state.reason}); autoPubGet is off.`);
        }
      }
      const engine = await this.sessions.engineFor(root);
      await engine.filesChanged([path.join(root, 'pubspec.yaml'), path.join(root, '.dart_tool', 'package_config.json')]);
      const current = (await engine.packages()).packages;
      const changed = changedProfiles(this.profiles.get(root), current);
      this.profiles.set(root, current);
      this.changedEmitter.fire();
      for (const p of current.filter((p) => p.direct)) this.logger.info(`Learned ${p.name} ${p.version ?? ''}: ${profileSummary(p)}`);
      if (notify && changed.length) {
        const text = changed.map((p) => `${p.name} ${p.version ?? ''} — ${profileSummary(p)}`).join('\n');
        void vscode.window.showInformationMessage(`Flutter Designer analyzed ${changed.map((p) => p.name).join(', ')}.`, { detail: text, modal: false }, 'Show').then((choice) => {
          if (choice === 'Show') void vscode.commands.executeCommand('flutterDesigner.dependencies.focus');
        });
      }
    } catch (error) {
      this.logger.warn(`Dependency sync failed: ${describeError(error)}`);
    } finally {
      this.running.delete(root);
    }
  }

  /** `flutter pub get`, its output streamed to the log, bounded in time. */
  private pubGet(root: string, timeoutMs = 180000): Promise<void> {
    const toolchain = resolveToolchain();
    const flutter = toolchain.flutterRoot ? path.join(toolchain.flutterRoot, 'bin', process.platform === 'win32' ? 'flutter.bat' : 'flutter') : 'flutter';
    return Promise.resolve(
      vscode.window.withProgress(
        { location: vscode.ProgressLocation.Window, title: 'Flutter Designer: flutter pub get' },
        () =>
          new Promise<void>((resolve, reject) => {
            const child = spawn(flutter, ['pub', 'get'], { cwd: root, shell: process.platform === 'win32', windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
            const log = (chunk: Buffer) => {
              for (const line of chunk.toString().split(/\r?\n/)) if (line.trim()) this.logger.info(`pub get: ${line.trim()}`);
            };
            child.stdout.on('data', log);
            child.stderr.on('data', log);
            const timer = setTimeout(() => {
              child.kill();
              reject(new Error(`flutter pub get did not finish in ${timeoutMs / 1000}s (another flutter command holding the lock?)`));
            }, timeoutMs);
            child.on('error', (error) => {
              clearTimeout(timer);
              reject(error);
            });
            child.on('exit', (code) => {
              clearTimeout(timer);
              if (code === 0) resolve();
              else reject(new Error(`flutter pub get exited with code ${code}`));
            });
          }),
      ),
    );
  }

  dispose(): void {
    for (const t of this.timers.values()) clearTimeout(t);
    for (const d of this.disposables) d.dispose();
  }
}

type DependencyNode =
  | { kind: 'project'; root: string }
  | { kind: 'package'; root: string; profile: PackageProfile }
  | { kind: 'detail'; label: string; description?: string; icon: string };

/** "Dependencies": what the designer learned from each package of the pubspec. */
export class DependenciesView implements vscode.TreeDataProvider<DependencyNode>, vscode.Disposable {
  private readonly changed = new vscode.EventEmitter<DependencyNode | undefined>();
  readonly onDidChangeTreeData = this.changed.event;
  private readonly subscription: vscode.Disposable;

  constructor(private readonly service: DependencyService) {
    this.subscription = service.onDidChange(() => this.changed.fire(undefined));
  }

  refresh(): void {
    for (const root of this.service.projects()) void this.service.sync(root, false);
  }

  getTreeItem(node: DependencyNode): vscode.TreeItem {
    switch (node.kind) {
      case 'project': {
        const item = new vscode.TreeItem(path.basename(node.root), vscode.TreeItemCollapsibleState.Expanded);
        item.iconPath = new vscode.ThemeIcon('folder-library');
        return item;
      }
      case 'package': {
        const p = node.profile;
        const item = new vscode.TreeItem(p.name, vscode.TreeItemCollapsibleState.Collapsed);
        item.description = `${p.version ?? ''}${p.direct ? '' : ' (via another package)'} — ${profileSummary(p)}`;
        item.tooltip = new vscode.MarkdownString(`**${p.name}** ${p.version ?? ''}\n\n${profileSummary(p)}`);
        item.iconPath = new vscode.ThemeIcon(p.direct ? 'package' : 'link');
        return item;
      }
      case 'detail': {
        const item = new vscode.TreeItem(node.label);
        item.description = node.description;
        item.tooltip = node.description;
        item.iconPath = new vscode.ThemeIcon(node.icon);
        return item;
      }
    }
  }

  async getChildren(node?: DependencyNode): Promise<DependencyNode[]> {
    if (!node) {
      const roots = this.service.projects();
      for (const root of roots) void this.service.ensure(root);
      return roots.length === 1 ? this.packages(roots[0]) : roots.map((root) => ({ kind: 'project' as const, root }));
    }
    if (node.kind === 'project') return this.packages(node.root);
    if (node.kind === 'package') {
      const p = node.profile;
      const rows: DependencyNode[] = [];
      if (p.widgetCount) rows.push({ kind: 'detail', label: `${p.widgetCount} widgets in the palette`, description: p.widgets.join(', '), icon: 'symbol-class' });
      for (const l of p.state.lookups) rows.push({ kind: 'detail', label: l, description: 'reads registered state', icon: 'symbol-method' });
      for (const k of p.state.keys) rows.push({ kind: 'detail', label: k, description: 'reads state by key', icon: 'key' });
      for (const w of p.state.wrappers) rows.push({ kind: 'detail', label: w, description: 'rebuilds bound widgets', icon: 'sync' });
      if (p.state.registered.length) rows.push({ kind: 'detail', label: 'Registered by the app', description: p.state.registered.join(', '), icon: 'symbol-variable' });
      if (p.accessors.length) rows.push({ kind: 'detail', label: `${p.accessors.length} BuildContext values`, description: p.accessors.join(', '), icon: 'symbol-property' });
      for (const r of p.recipes) rows.push({ kind: 'detail', label: `Recipe ${r}`, icon: 'wrench' });
      return rows.length ? rows : [{ kind: 'detail', label: 'Nothing designer-relevant found', icon: 'info' }];
    }
    return [];
  }

  private packages(root: string): DependencyNode[] {
    const profiles = this.service.profilesOf(root);
    if (!profiles) return [{ kind: 'detail', label: 'Analyzing dependencies…', icon: 'loading~spin' }];
    return profiles.map((profile) => ({ kind: 'package' as const, root, profile }));
  }

  dispose(): void {
    this.subscription.dispose();
    this.changed.dispose();
  }
}
