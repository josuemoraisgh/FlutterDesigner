import { execFile } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';
import { checkFlutterVersion, readFlutterVersion } from '../core/compat/flutterVersion';
import { Logger, describeError } from '../core/logger';
import { findProjectRoot, resolveToolchain } from './environment';
import { SessionManager } from './sessionManager';

/**
 * Starts debug sessions of the app through the generated designer
 * entrypoint, and enables projects (adds the runtime as a dev_dependency).
 */
export class DesignLauncher {
  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly sessions: SessionManager,
    private readonly logger: Logger,
  ) {}

  private projectRoot(): string {
    const root = findProjectRoot(vscode.window.activeTextEditor?.document.uri);
    if (!root) throw new Error('Open a Flutter project (a folder with pubspec.yaml) first.');
    return root;
  }

  /** Path of the runtime package to depend on (setting, bundled copy, monorepo). */
  private runtimePackagePath(): string {
    const configured = vscode.workspace.getConfiguration('flutterDesigner').get<string>('runtimePackagePath');
    const candidates = [
      configured,
      path.join(this.context.extensionPath, 'runtime', 'flutter_designer_runtime'),
      path.join(this.context.extensionPath, '..', 'flutter_designer_runtime'),
    ];
    for (const c of candidates) if (c && fs.existsSync(path.join(c, 'pubspec.yaml'))) return c;
    throw new Error('flutter_designer_runtime package not found. Set "flutterDesigner.runtimePackagePath".');
  }

  /** Adds flutter_designer_runtime as a dev_dependency (never a regular one). */
  async enableProject(root = this.projectRoot()): Promise<void> {
    const runtime = this.runtimePackagePath();
    let relative = path.relative(root, runtime).replace(/\\/g, '/');
    if (!relative.startsWith('.')) relative = `./${relative}`;
    const toolchain = resolveToolchain();
    const flutter = toolchain.flutterRoot ? path.join(toolchain.flutterRoot, 'bin', process.platform === 'win32' ? 'flutter.bat' : 'flutter') : 'flutter';
    const descriptor = `dev:flutter_designer_runtime:${JSON.stringify({ path: relative })}`;
    await vscode.window.withProgress(
      { location: vscode.ProgressLocation.Notification, title: 'Flutter Designer: adding flutter_designer_runtime (dev_dependency)…' },
      () =>
        new Promise<void>((resolve, reject) => {
          execFile(flutter, ['pub', 'add', descriptor], { cwd: root, shell: process.platform === 'win32', windowsHide: true }, (error, stdout, stderr) => {
            this.logger.info(`flutter pub add: ${stdout}${stderr}`);
            if (error) reject(new Error(`flutter pub add failed: ${stderr || error.message}`));
            else resolve();
          });
        }),
    );
    const engine = await this.sessions.engineFor(root);
    await engine.filesChanged([path.join(root, 'pubspec.yaml'), path.join(root, '.dart_tool', 'package_config.json')]);
  }

  /**
   * Generates `.dart_tool/flutter_designer/designer_main.dart` and launches a
   * normal Dart-Code debug session with it as `program`.
   */
  async startDesignSession(): Promise<void> {
    const root = this.projectRoot();
    const toolchain = resolveToolchain();
    const check = checkFlutterVersion(toolchain.flutterRoot ? readFlutterVersion(toolchain.flutterRoot) : undefined);
    if (check.status === 'unsupported') throw new Error(check.message);
    if (check.status === 'unknown') this.logger.warn(check.message);
    const engine = await this.sessions.engineFor(root);
    const info = await engine.projectInfo();
    if (!info.hasDesignerRuntime) {
      const choice = await vscode.window.showInformationMessage(
        'Flutter Designer needs its debug-only runtime as a dev_dependency of this project (release builds are not affected).',
        { modal: true },
        'Add dev_dependency',
      );
      if (choice !== 'Add dev_dependency') return;
      await this.enableProject(root);
    }
    const target = vscode.workspace.getConfiguration('flutterDesigner').get<string>('target', 'lib/main.dart');
    const entry = await engine.generateEntrypoint(target);
    this.logger.info(`Designer entrypoint: ${entry.path}`);
    const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(root));
    const ok = await vscode.debug.startDebugging(folder, {
      type: 'dart',
      request: 'launch',
      name: 'Flutter Designer',
      program: entry.path,
      cwd: root,
      flutterMode: 'debug',
      // Dart-Code infers Dart-vs-Flutter from the program path and treats
      // anything under .dart_tool/ as a plain Dart program; be explicit.
      debuggerType: 'Flutter',
      flutterDesigner: true,
      deviceId: vscode.workspace.getConfiguration('flutterDesigner').get<string>('deviceId') || undefined,
      toolArgs: vscode.workspace.getConfiguration('flutterDesigner').get<string[]>('extraRunArgs', []),
    });
    if (!ok) throw new Error('VS Code could not start the Dart debug session (is the Flutter extension installed?).');
  }

  /** Attaches to an app whose VM service URI the user provides. */
  async attachToUri(): Promise<void> {
    const uri = await vscode.window.showInputBox({
      title: 'Flutter Designer: attach',
      prompt: 'VM service URI of a running debug app started with the designer entrypoint',
      placeHolder: 'ws://127.0.0.1:12345/abcdef=/ws',
      ignoreFocusOut: true,
    });
    if (!uri) return;
    try {
      await this.sessions.connect(uri);
    } catch (error) {
      void vscode.window.showErrorMessage(describeError(error));
    }
  }
}
