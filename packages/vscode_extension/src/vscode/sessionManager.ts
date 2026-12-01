import * as vscode from 'vscode';
import { FileSnapshotSink, SessionBridge } from '../core/agents/sessionBridge';
import { checkFlutterVersion, readFlutterVersion } from '../core/compat/flutterVersion';
import { CodeEngine, CodeEngineProcess, resolveEngineLaunch } from '../core/engine/codeEngine';
import { Emitter } from '../core/events';
import { EditHistory } from '../core/history/editHistory';
import { Logger, describeError } from '../core/logger';
import { ReloadCoordinator, VmServiceHotReloader } from '../core/reload/hotReload';
import { IncompatibleProtocolError } from '../core/runtime/protocol';
import { DesignerRuntime } from '../core/runtime/designerRuntime';
import { InspectorRuntime } from '../core/runtime/inspectorRuntime';
import { RuntimeClient } from '../core/runtime/runtimeClient';
import { DesignSession } from '../core/session/designSession';
import { UserInteraction } from '../core/session/ports';
import { VmServiceClient } from '../core/vmService/vmServiceClient';
import { DapHotReloader, VsCodeDocumentStore } from './adapters';
import { findProjectRoot, resolveToolchain } from './environment';

export type ConnectionState =
  | { kind: 'idle' }
  | { kind: 'connecting'; detail: string }
  | { kind: 'connected'; detail: string }
  | { kind: 'noRuntime'; detail: string }
  | { kind: 'error'; detail: string };

/**
 * Connects VS Code debug sessions of Flutter apps to the designer.
 *
 * Detects the VM service URI through the Dart debug adapter's
 * `dart.debuggerUris` custom event, checks whether the app runs the designer
 * runtime, starts the code engine for the project and creates the
 * [DesignSession]. Disconnects cleanly when the app stops; the app keeps
 * running if the extension goes away (the runtime's lease reverts it to RUN).
 */
export class SessionManager implements vscode.Disposable {
  private readonly disposables: vscode.Disposable[] = [];
  private readonly engines = new Map<string, Promise<CodeEngineProcess>>();
  private current:
    | {
        session: DesignSession;
        runtime: DesignerRuntime;
        vm: VmServiceClient;
        reloader: VmServiceHotReloader;
        debugSession?: vscode.DebugSession;
        bridge?: SessionBridge;
        vmServiceUri: string;
      }
    | undefined;
  private _state: ConnectionState = { kind: 'idle' };
  readonly history = new EditHistory();

  private readonly sessionEmitter = new Emitter<DesignSession | undefined>();
  private readonly stateEmitter = new Emitter<ConnectionState>();
  readonly onDidChangeSession = this.sessionEmitter.event;
  readonly onDidChangeState = this.stateEmitter.event;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly logger: Logger,
    private readonly ui: UserInteraction,
  ) {
    this.disposables.push(
      vscode.debug.onDidReceiveDebugSessionCustomEvent((e) => {
        if (e.event === 'dart.debuggerUris' && e.body?.vmServiceUri) {
          void this.connect(e.body.vmServiceUri as string, e.session);
        }
      }),
      vscode.debug.onDidTerminateDebugSession((s) => {
        if (this.current?.debugSession?.id === s.id) this.disconnect('The debug session ended.');
      }),
      // Agents must not overwrite files with unsaved editor changes.
      vscode.workspace.onDidChangeTextDocument((e) => {
        if (e.document.languageId === 'dart') this.current?.bridge?.schedule(400);
      }),
      vscode.workspace.onDidSaveTextDocument(() => this.current?.bridge?.schedule(50)),
    );
  }

  get session(): DesignSession | undefined {
    return this.current?.session;
  }

  /** VM service of the connected app (for the embedded DevTools pages). */
  get vmServiceUri(): string | undefined {
    return this.current?.vmServiceUri;
  }

  /** The debug session of the connected app (its launch configuration). */
  get debugSession(): vscode.DebugSession | undefined {
    return this.current?.debugSession;
  }

  get state(): ConnectionState {
    return this._state;
  }

  private setState(state: ConnectionState): void {
    this._state = state;
    this.stateEmitter.fire(state);
    void vscode.commands.executeCommand('setContext', 'flutterDesigner.connected', state.kind === 'connected');
  }

  /** Code engine for [projectRoot] (one long-lived process per project). */
  engineFor(projectRoot: string): Promise<CodeEngine> {
    let engine = this.engines.get(projectRoot);
    if (!engine) {
      const toolchain = resolveToolchain();
      const launch = resolveEngineLaunch({
        configured: vscode.workspace.getConfiguration('flutterDesigner').get<string>('engine.path') || undefined,
        extensionPath: this.context.extensionPath,
        dartExecutable: toolchain.dartExecutable,
        dartSdk: toolchain.dartSdk,
      });
      engine = CodeEngineProcess.start(launch, projectRoot, toolchain.dartSdk, this.logger);
      engine.catch(() => this.engines.delete(projectRoot));
      this.engines.set(projectRoot, engine);
    }
    return engine;
  }

  /** Connects to a VM service (from a debug session or a pasted URI). */
  async connect(vmServiceUri: string, debugSession?: vscode.DebugSession): Promise<void> {
    this.disconnect();
    const projectRoot =
      findProjectRoot(debugSession?.configuration.cwd ? vscode.Uri.file(debugSession.configuration.cwd) : undefined) ??
      findProjectRoot(vscode.window.activeTextEditor?.document.uri);
    if (!projectRoot) {
      this.setState({ kind: 'error', detail: 'No Flutter project (pubspec.yaml) found in the workspace.' });
      return;
    }
    this.setState({ kind: 'connecting', detail: 'Connecting to the app…' });
    const toolchain = resolveToolchain();
    const version = checkFlutterVersion(toolchain.flutterRoot ? readFlutterVersion(toolchain.flutterRoot) : undefined);
    if (version.status === 'unsupported') {
      // Not blocking: basic mode may work, but it is not supported.
      this.logger.warn(version.message);
      void vscode.window.showWarningMessage(version.message);
    }
    let vm: VmServiceClient | undefined;
    let runtime: DesignerRuntime | undefined;
    try {
      vm = await VmServiceClient.connect(vmServiceUri, this.logger);
      runtime = new RuntimeClient(vm, this.logger);
      if (!(await runtime.attach())) {
        this.setState({ kind: 'connecting', detail: 'Waiting for the designer runtime…' });
        const designerLaunch = debugSession?.configuration.flutterDesigner === true;
        try {
          await runtime.waitUntilReady(designerLaunch ? 120000 : 6000);
        } catch (error) {
          if (designerLaunch) throw error;
          // Plain F5 app: fall back to basic mode (Flutter Inspector only).
          runtime.dispose();
          runtime = new InspectorRuntime(vm, this.logger);
          this.setState({ kind: 'connecting', detail: 'No designer runtime — connecting in basic mode…' });
          if (!(await runtime.attach())) await runtime.waitUntilReady(60000);
        }
      }
      const engine = await this.engineFor(projectRoot);
      const vmReloader = new VmServiceHotReloader(vm, () => runtime!.currentIsolateId, this.logger);
      await vmReloader.init();
      const reloader = debugSession ? new DapHotReloader(() => this.current?.debugSession, vmReloader) : vmReloader;
      const onSaveConfigured = vscode.workspace.getConfiguration('dart').get<string>('flutterHotReloadOnSave', 'manual') !== 'never';
      const session = new DesignSession({
        runtime,
        engine,
        documents: new VsCodeDocumentStore(),
        reload: new ReloadCoordinator(reloader, runtime.onReassembled, this.logger, () =>
          debugSession && onSaveConfigured
            ? vscode.workspace.getConfiguration('flutterDesigner').get<number>('reloadWaitMs', 1200)
            : 0,
          30000,
          () => runtime!.capabilities.has('reassembleEvents'),
        ),
        history: this.history,
        ui: this.ui,
        logger: this.logger,
        projectRoot,
      });
      this.current = { session, runtime, vm, reloader: vmReloader, debugSession, vmServiceUri };
      vm.onClose(() => this.disconnect('The app disconnected.'));
      await session.start();
      if (vscode.workspace.getConfiguration('flutterDesigner').get<boolean>('agents.shareSession', true)) {
        this.current.bridge = new SessionBridge(
          session,
          new FileSnapshotSink(projectRoot),
          { projectRoot, vmServiceUri, runtime: runtime.kind },
          () => vscode.workspace.textDocuments.filter((d) => d.isDirty && d.languageId === 'dart').map((d) => d.uri.fsPath),
        );
      }
      const basic = runtime.kind === 'inspector' ? ' · basic mode (Flutter Inspector)' : '';
      const scope =
        session.info.kind === 'component'
          ? `component ${session.info.component}${session.info.context === 'application' ? ' in the app context' : ''}`
          : (debugSession?.name ?? 'attached');
      this.setState({ kind: 'connected', detail: `${projectRoot.split(/[\\/]/).pop()} — ${scope}${basic}` });
      this.sessionEmitter.fire(session);
      // "✎ Design" on a component opens it straight in DESIGN mode.
      const launch = debugSession?.configuration.flutterDesignerComponent as { mode?: string } | undefined;
      if (launch?.mode === 'design' && session.mode !== 'design') await session.setMode('design');
    } catch (error) {
      if (error instanceof IncompatibleProtocolError) {
        this.setState({ kind: 'error', detail: error.message });
        this.ui.error(error.message);
      } else if (runtime && !runtime.isReady) {
        this.setState({
          kind: 'noRuntime',
          detail: 'This app was not started with the designer entrypoint. Use "Flutter Designer: Start Design Session".',
        });
        this.logger.info(describeError(error));
      } else {
        this.setState({ kind: 'error', detail: describeError(error) });
        this.logger.error('Could not connect the designer', error);
      }
      runtime?.dispose();
      vm?.dispose();
      this.current = undefined;
    }
  }

  disconnect(reason?: string): void {
    const current = this.current;
    if (!current) return;
    this.current = undefined;
    current.bridge?.dispose();
    current.session.dispose();
    current.runtime.dispose();
    current.reloader.dispose();
    current.vm.dispose();
    this.history.clear();
    this.sessionEmitter.fire(undefined);
    this.setState({ kind: 'idle' });
    if (reason) this.logger.info(reason);
  }

  dispose(): void {
    this.disconnect();
    for (const d of this.disposables) d.dispose();
    for (const engine of this.engines.values()) void engine.then((e) => e.dispose()).catch(() => undefined);
    this.engines.clear();
  }
}
