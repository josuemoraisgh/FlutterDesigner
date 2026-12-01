import { Disposable, Emitter, Event } from '../events';
import { DesignerRuntime, NodeTarget, RuntimeError } from './designerRuntime';
import { Logger } from '../logger';
import { VmEvent, VmService, VmServiceError } from '../vmService/vmServiceClient';
import {
  ActionRequestedEvent,
  ComponentErrorEvent,
  DesignTree,
  DesignerMode,
  DropRequestedEvent,
  EVENT_PREFIX,
  EXTENSION_PREFIX,
  Events,
  HandshakeResult,
  IncompatibleProtocolError,
  Methods,
  MoveRequestedEvent,
  NodeDetails,
  NodeRef,
  PROTOCOL_VERSION,
  Screenshot,
  SelectionChangedEvent,
  ViewportConfig,
  SourceLocation,
  isCompatible,
} from './protocol';

export { RuntimeError } from './designerRuntime';
export type { NodeTarget } from './designerRuntime';

/**
 * Typed client of the Flutter Designer runtime protocol.
 *
 * Owns isolate tracking: the designer isolate is the one exposing
 * `ext.flutter_designer.handshake`. A hot restart replaces the isolate; the
 * client then fires [onRuntimeReady] with `restarted: true` so the session
 * can re-handshake and restore its state.
 */
export class RuntimeClient implements DesignerRuntime {
  readonly kind = 'designer' as const;
  private _capabilities = new Set<string>([
    'selection', 'hover', 'tree', 'placement', 'dragMove', 'keyboard', 'screenshot', 'palettePreviews', 'viewport', 'theme',
    'reassembleEvents',
  ]);

  get capabilities(): ReadonlySet<string> {
    return this._capabilities;
  }

  private isolateId: string | undefined;
  private readonly subscriptions: Disposable[] = [];
  private readonly emitters: Emitter<any>[] = [];
  private pingTimer: NodeJS.Timeout | undefined;

  private emitter<T>(): Emitter<T> {
    const e = new Emitter<T>();
    this.emitters.push(e);
    return e;
  }

  private readonly readyEmitter = this.emitter<{ isolateId: string; restarted: boolean }>();
  private readonly selectionEmitter = this.emitter<SelectionChangedEvent>();
  private readonly modeEmitter = this.emitter<{ mode: DesignerMode; reason?: string }>();
  private readonly treeEmitter = this.emitter<{ fingerprint: number }>();
  private readonly dropEmitter = this.emitter<DropRequestedEvent>();
  private readonly moveEmitter = this.emitter<MoveRequestedEvent>();
  private readonly actionEmitter = this.emitter<ActionRequestedEvent>();
  private readonly reassembledEmitter = this.emitter<{ selection: NodeRef | null }>();
  private readonly componentErrorEmitter = this.emitter<ComponentErrorEvent>();
  private readonly disconnectEmitter = this.emitter<void>();

  readonly onRuntimeReady: Event<{ isolateId: string; restarted: boolean }> = this.readyEmitter.event;
  readonly onSelectionChanged: Event<SelectionChangedEvent> = this.selectionEmitter.event;
  readonly onModeChanged: Event<{ mode: DesignerMode; reason?: string }> = this.modeEmitter.event;
  readonly onTreeChanged: Event<{ fingerprint: number }> = this.treeEmitter.event;
  readonly onDropRequested: Event<DropRequestedEvent> = this.dropEmitter.event;
  readonly onMoveRequested: Event<MoveRequestedEvent> = this.moveEmitter.event;
  readonly onActionRequested: Event<ActionRequestedEvent> = this.actionEmitter.event;
  readonly onReassembled: Event<{ selection: NodeRef | null }> = this.reassembledEmitter.event;
  readonly onComponentError: Event<ComponentErrorEvent> = this.componentErrorEmitter.event;
  readonly onDisconnected: Event<void> = this.disconnectEmitter.event;

  constructor(readonly vm: VmService, private readonly logger: Logger) {}

  get currentIsolateId(): string | undefined {
    return this.isolateId;
  }

  get isReady(): boolean {
    return this.isolateId !== undefined;
  }

  /** Subscribes to streams and locates the designer isolate (if already up). */
  async attach(): Promise<boolean> {
    this.subscriptions.push(this.vm.onEvent('Isolate')((e) => this.handleIsolateEvent(e)));
    this.subscriptions.push(this.vm.onEvent('Extension')((e) => this.handleExtensionEvent(e)));
    this.subscriptions.push(this.vm.onClose(() => this.handleDisconnect()));
    await this.vm.streamListen('Isolate');
    await this.vm.streamListen('Extension');
    const vm = await this.vm.call<{ isolates: { id: string; name: string }[] }>('getVM');
    for (const isolate of vm.isolates) {
      try {
        const details = await this.vm.call<{ extensionRPCs?: string[] }>('getIsolate', { isolateId: isolate.id });
        if (details.extensionRPCs?.includes(EXTENSION_PREFIX + Methods.handshake)) {
          this.setIsolate(isolate.id, false);
          return true;
        }
      } catch (error) {
        this.logger.trace(`getIsolate ${isolate.id} failed: ${error}`);
      }
    }
    this.logger.info('Designer runtime not registered yet; waiting for ext.flutter_designer.handshake…');
    return false;
  }

  /** Resolves once a designer isolate is available. */
  waitUntilReady(timeoutMs: number): Promise<void> {
    if (this.isolateId) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        sub.dispose();
        reject(new Error('The app does not expose the Flutter Designer runtime (was it started with the designer entrypoint?)'));
      }, timeoutMs);
      const sub = this.onRuntimeReady(() => {
        clearTimeout(timer);
        sub.dispose();
        resolve();
      });
    });
  }

  private setIsolate(isolateId: string, restarted: boolean): void {
    this.isolateId = isolateId;
    this.logger.info(`Designer runtime found on isolate ${isolateId}${restarted ? ' (after restart)' : ''}`);
    this.readyEmitter.fire({ isolateId, restarted });
  }

  private handleIsolateEvent(event: VmEvent): void {
    const id = event.isolate?.id;
    if (event.kind === 'ServiceExtensionAdded' && event.extensionRPC === EXTENSION_PREFIX + Methods.handshake && id) {
      const restarted = this.isolateId !== undefined && this.isolateId !== id;
      if (this.isolateId !== id) this.setIsolate(id, restarted || this.wasEverReady);
      this.wasEverReady = true;
    } else if (event.kind === 'IsolateExit' && id && id === this.isolateId) {
      this.logger.info('Designer isolate exited (hot restart or app stop).');
      this.isolateId = undefined;
    }
  }

  private wasEverReady = false;

  private handleExtensionEvent(event: VmEvent): void {
    const kind = event.extensionKind;
    if (!kind?.startsWith(EVENT_PREFIX)) return;
    if (event.isolate?.id && this.isolateId && event.isolate.id !== this.isolateId) return;
    const data = (event.extensionData ?? {}) as any;
    switch (kind.substring(EVENT_PREFIX.length)) {
      case Events.selectionChanged:
        this.selectionEmitter.fire(data);
        break;
      case Events.modeChanged:
        this.modeEmitter.fire(data);
        break;
      case Events.treeChanged:
        this.treeEmitter.fire(data);
        break;
      case Events.dropRequested:
        this.dropEmitter.fire(data);
        break;
      case Events.moveRequested:
        this.moveEmitter.fire(data);
        break;
      case Events.actionRequested:
        this.actionEmitter.fire(data);
        break;
      case Events.reassembled:
        this.reassembledEmitter.fire(data);
        break;
      case Events.componentError:
        this.componentErrorEmitter.fire(data);
        break;
      case Events.ready:
        break;
    }
  }

  private handleDisconnect(): void {
    this.isolateId = undefined;
    this.stopPing();
    this.disconnectEmitter.fire();
  }

  private requireIsolate(): string {
    if (!this.isolateId) throw new RuntimeError('notReady', 'The designer runtime is not connected.');
    return this.isolateId;
  }

  private async invoke<T>(method: string, params: Record<string, unknown> = {}): Promise<T> {
    const isolateId = this.requireIsolate();
    const args: Record<string, string> = {};
    for (const [key, value] of Object.entries(params)) {
      if (value === undefined || value === null) continue;
      args[key] = typeof value === 'string' ? value : typeof value === 'object' ? JSON.stringify(value) : String(value);
    }
    try {
      return await this.vm.call<T>(EXTENSION_PREFIX + method, { isolateId, ...args });
    } catch (error) {
      if (error instanceof VmServiceError) {
        const details = (error.data as { details?: string } | undefined)?.details;
        if (details) {
          try {
            const parsed = JSON.parse(details) as { code?: string; message?: string };
            throw new RuntimeError(parsed.code ?? 'runtimeError', parsed.message ?? details);
          } catch (parseError) {
            if (parseError instanceof RuntimeError) throw parseError;
          }
        }
      }
      throw error;
    }
  }

  async handshake(projectRoots: string[]): Promise<HandshakeResult> {
    try {
      const result = await this.invoke<HandshakeResult>(Methods.handshake, {
        protocolVersion: PROTOCOL_VERSION,
        clientName: 'flutter-designer-vscode',
        projectRoots,
      });
      if (!isCompatible(result.protocolVersion)) {
        throw new IncompatibleProtocolError(`Runtime protocol ${result.protocolVersion} is incompatible with ${PROTOCOL_VERSION}`);
      }
      // Feature detection: what this runtime version announces (newer ones add more).
      for (const capability of result.capabilities ?? []) this._capabilities.add(capability);
      this.startPing();
      return result;
    } catch (error) {
      if (error instanceof RuntimeError && error.code === 'incompatibleProtocol') {
        throw new IncompatibleProtocolError(error.message);
      }
      throw error;
    }
  }

  private startPing(): void {
    this.stopPing();
    this.pingTimer = setInterval(() => {
      if (!this.isolateId) return;
      this.invoke(Methods.ping).catch((e) => this.logger.trace(`ping failed: ${e}`));
    }, 10000);
    this.pingTimer.unref?.();
  }

  private stopPing(): void {
    if (this.pingTimer) clearInterval(this.pingTimer);
    this.pingTimer = undefined;
  }

  setMode(mode: DesignerMode): Promise<{ mode: DesignerMode }> {
    return this.invoke(Methods.setMode, { mode });
  }

  getState(): Promise<{ mode: DesignerMode; selection: NodeDetails | null; placement: string | null }> {
    return this.invoke(Methods.getState);
  }

  getTree(): Promise<DesignTree> {
    return this.invoke(Methods.getTree);
  }

  getNode(target: NodeTarget): Promise<NodeDetails> {
    return this.invoke(Methods.getNode, target as Record<string, unknown>);
  }

  async select(target: NodeTarget, opts: { additive?: boolean } = {}): Promise<NodeDetails | null> {
    const result = await this.invoke<{ node: NodeDetails | null }>(Methods.select, {
      ...(target as Record<string, unknown>),
      additive: opts.additive ? 'true' : undefined,
    });
    return result.node;
  }

  /** The app's ThemeData snapshot (null when the app has no Material theme). */
  async setInspectorSync(announce: boolean): Promise<unknown> {
    if (!this.capabilities.has('inspectorSync')) return null;
    return this.invoke(Methods.setInspectorSync, { announce });
  }

  async getTheme(): Promise<Record<string, any> | null> {
    return (await this.invoke<{ theme: Record<string, any> | null }>(Methods.getTheme)).theme;
  }

  /** Emulates a device in the running app (null restores the real window). */
  setViewport(config: ViewportConfig | null): Promise<unknown> {
    return this.invoke(Methods.setViewport, (config ?? {}) as Record<string, unknown>);
  }

  async selectRelative(direction: 'parent' | 'firstChild' | 'nextSibling' | 'previousSibling'): Promise<NodeDetails | null> {
    const result = await this.invoke<{ node: NodeDetails | null }>(Methods.selectRelative, { direction });
    return result.node;
  }

  clearSelection(): Promise<unknown> {
    return this.invoke(Methods.clearSelection);
  }

  highlight(target: NodeTarget | null): Promise<unknown> {
    return this.invoke(Methods.highlight, (target ?? {}) as Record<string, unknown>);
  }

  beginPlacement(token: string, label: string): Promise<unknown> {
    return this.invoke(Methods.beginPlacement, { token, label });
  }

  cancelPlacement(): Promise<unknown> {
    return this.invoke(Methods.cancelPlacement);
  }

  /** PNG of the node as painted by Flutter (live preview). */
  screenshot(target: NodeTarget, maxSize = 320): Promise<Screenshot> {
    return this.invoke(Methods.screenshot, { ...(target as Record<string, unknown>), maxSize });
  }

  /** Real rendering of a palette entry (generated preview factories). */
  renderPreview(id: string, maxSize = 240): Promise<Screenshot & { available?: boolean }> {
    return this.invoke(Methods.renderPreview, { id, maxSize });
  }

  /** Automation: synthetic pointer input through the real gesture pipeline. */
  simulatePointer(kind: 'tap' | 'hover' | 'drag', x: number, y: number, to?: { x: number; y: number }): Promise<unknown> {
    return this.invoke(Methods.simulatePointer, { kind, x, y, toX: to?.x, toY: to?.y });
  }

  dispose(): void {
    this.stopPing();
    while (this.subscriptions.length) this.subscriptions.pop()?.dispose();
    for (const e of this.emitters) e.dispose();
  }
}
