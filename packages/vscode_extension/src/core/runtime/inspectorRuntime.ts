import { pathToFileURL } from 'url';
import { Disposable, Emitter, Event } from '../events';
import { Logger } from '../logger';
import { VmEvent, VmService } from '../vmService/vmServiceClient';
import { DesignerRuntime, NodeTarget, RuntimeError } from './designerRuntime';
import {
  ActionRequestedEvent,
  ComponentErrorEvent,
  DesignTree,
  DesignerMode,
  DropRequestedEvent,
  HandshakeResult,
  MoveRequestedEvent,
  NodeDetails,
  NodeRef,
  PROTOCOL_VERSION,
  Screenshot,
  SelectionChangedEvent,
  SourceLocation,
  TreeNode,
} from './protocol';

const INSPECTOR = 'ext.flutter.inspector.';
const GROUP = 'flutter-designer-basic';

interface InspectorNode {
  valueId?: string;
  widgetRuntimeType?: string;
  description?: string;
  textPreview?: string;
  creationLocation?: { file: string; line: number; column: number };
  createdByLocalProject?: boolean;
  children?: InspectorNode[];
}

/**
 * Basic mode: designs apps started *without* the designer entrypoint (plain
 * F5), using only the Flutter Inspector service extensions every debug app
 * has. Selection comes from Flutter's own select mode (`navigate` events on
 * the ToolEvent stream); the tree from the Inspector summary tree; previews
 * from the Inspector screenshot. Placement, drag-move, viewport, palette
 * previews and theme need the designer runtime and are reported as
 * unsupported.
 */
export class InspectorRuntime implements DesignerRuntime {
  readonly kind = 'inspector' as const;
  /** No `reassembleEvents`: reload completion is detected from the reload call. */
  readonly capabilities: ReadonlySet<string> = new Set(['selection', 'tree', 'screenshot']);

  private isolateId: string | undefined;
  private wasReady = false;
  private readonly subscriptions: Disposable[] = [];
  private readonly emitters: Emitter<any>[] = [];
  private tree: DesignTree | undefined;
  private parents = new Map<string, TreeNode>();
  private nodes = new Map<string, TreeNode>();
  private projectRoots: string[] = [];
  /** Every id ever handed out -> its source location (ids die with groups). */
  private readonly known = new Map<string, SourceLocation & { occurrence: number }>();

  private emitter<T>(): Emitter<T> {
    const e = new Emitter<T>();
    this.emitters.push(e);
    return e;
  }

  private readonly readyEmitter = this.emitter<{ isolateId: string; restarted: boolean }>();
  private readonly selectionEmitter = this.emitter<SelectionChangedEvent>();
  private readonly modeEmitter = this.emitter<{ mode: DesignerMode; reason?: string }>();
  private readonly treeEmitter = this.emitter<{ fingerprint: number }>();
  private readonly reassembledEmitter = this.emitter<{ selection: NodeRef | null }>();
  private readonly disconnectEmitter = this.emitter<void>();
  private readonly never = this.emitter<any>();

  readonly onRuntimeReady = this.readyEmitter.event;
  readonly onSelectionChanged = this.selectionEmitter.event;
  readonly onModeChanged = this.modeEmitter.event;
  readonly onTreeChanged = this.treeEmitter.event;
  readonly onReassembled = this.reassembledEmitter.event;
  readonly onDisconnected = this.disconnectEmitter.event;
  readonly onDropRequested: Event<DropRequestedEvent> = this.never.event;
  readonly onMoveRequested: Event<MoveRequestedEvent> = this.never.event;
  readonly onActionRequested: Event<ActionRequestedEvent> = this.never.event;
  readonly onComponentError: Event<ComponentErrorEvent> = this.never.event;

  constructor(private readonly vm: VmService, private readonly logger: Logger) {}

  get currentIsolateId(): string | undefined {
    return this.isolateId;
  }

  get isReady(): boolean {
    return this.isolateId !== undefined;
  }

  async attach(): Promise<boolean> {
    this.subscriptions.push(
      this.vm.onEvent('Isolate')((e) => this.handleIsolate(e)),
      this.vm.onEvent('Extension')((e) => this.handleExtension(e)),
      this.vm.onEvent('ToolEvent')((e) => void this.handleToolEvent(e)),
      this.vm.onClose(() => {
        this.isolateId = undefined;
        this.disconnectEmitter.fire();
      }),
    );
    await this.vm.streamListen('Isolate');
    await this.vm.streamListen('Extension');
    await this.vm.streamListen('ToolEvent');
    const vm = await this.vm.call<{ isolates: { id: string }[] }>('getVM');
    for (const isolate of vm.isolates) {
      const details = await this.vm.call<{ extensionRPCs?: string[] }>('getIsolate', { isolateId: isolate.id });
      if (details.extensionRPCs?.includes(`${INSPECTOR}getRootWidgetTree`)) {
        this.setIsolate(isolate.id);
        return true;
      }
    }
    return false;
  }

  waitUntilReady(timeoutMs: number): Promise<void> {
    if (this.isolateId) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        sub.dispose();
        reject(new Error('The Flutter Inspector is not available (is this a Flutter debug app?)'));
      }, timeoutMs);
      const sub = this.onRuntimeReady(() => {
        clearTimeout(timer);
        sub.dispose();
        resolve();
      });
    });
  }

  private setIsolate(id: string): void {
    const restarted = this.wasReady && this.isolateId !== id;
    this.isolateId = id;
    this.wasReady = true;
    this.logger.info(`Basic mode: Flutter Inspector on isolate ${id}${restarted ? ' (after restart)' : ''}`);
    this.readyEmitter.fire({ isolateId: id, restarted });
  }

  private handleIsolate(e: VmEvent): void {
    if (e.kind === 'ServiceExtensionAdded' && e.extensionRPC === `${INSPECTOR}getRootWidgetTree` && e.isolate?.id && e.isolate.id !== this.isolateId) {
      this.setIsolate(e.isolate.id);
    } else if (e.kind === 'IsolateExit' && e.isolate?.id === this.isolateId) {
      this.isolateId = undefined;
    } else if (e.kind === 'IsolateReload' && e.isolate?.id === this.isolateId) {
      // flutter_tools reassembles right after the reload; give it a frame.
      setTimeout(() => this.reassembledEmitter.fire({ selection: null }), 400);
    }
  }

  private handleExtension(e: VmEvent): void {
    const data = (e.extensionData ?? {}) as Record<string, unknown>;
    if (e.extensionKind === 'Flutter.ServiceExtensionStateChanged' && data.extension === `${INSPECTOR}show`) {
      this.modeEmitter.fire({ mode: String(data.value) === 'true' ? 'design' : 'run' });
    }
  }

  private async handleToolEvent(e: VmEvent): Promise<void> {
    if (e.extensionKind !== 'navigate' || (e.isolate?.id && e.isolate.id !== this.isolateId)) return;
    const data = (e.extensionData ?? {}) as { fileUri?: string; line?: number; column?: number };
    this.logger.trace(`inspector navigate ${JSON.stringify(data)}`);
    try {
      // The navigate payload carries the creation location of the nearest
      // project widget: resolve it in a fresh summary tree.
      let node: NodeDetails | null = null;
      if (data.fileUri && data.line && data.column) {
        await this.getTree();
        const id = await this.resolveId({ file: data.fileUri, line: data.line, column: data.column });
        const tree = id ? this.nodes.get(id) : undefined;
        this.logger.trace(`inspector navigate -> ${id} ${tree?.type ?? 'not found'} (${this.nodes.size} nodes)`);
        if (tree) node = this.details(tree, await this.sizeOf(tree.id));
      }
      this.selectionEmitter.fire({ reason: 'pointer', node: node ?? (await this.selectedNode()), additional: [] });
    } catch (error) {
      this.logger.warn(`Basic mode selection failed: ${error instanceof Error ? error.stack : error}`);
    }
  }

  private async invoke<T>(method: string, params: Record<string, string | undefined> = {}): Promise<T> {
    const isolateId = this.isolateId;
    if (!isolateId) throw new RuntimeError('notReady', 'The app is not connected.');
    const args: Record<string, string> = {};
    for (const [k, v] of Object.entries(params)) if (v !== undefined) args[k] = v;
    const result = await this.vm.call<{ result?: T } & Record<string, unknown>>(INSPECTOR + method, { isolateId, ...args });
    return (result.result !== undefined ? result.result : result) as T;
  }

  private unsupported(feature: string): Promise<never> {
    return Promise.reject(
      new RuntimeError('unsupported', `${feature} needs the designer runtime. Run "Flutter Designer: Start Design Session" for the full designer.`),
    );
  }

  async handshake(projectRoots: string[]): Promise<HandshakeResult> {
    // Make the summary tree treat the project's files as "local".
    const variants = new Set<string>();
    for (const root of projectRoots) {
      variants.add(root);
      variants.add(root.replace(/^file:\/\/\/([a-z]):/, (_m, d: string) => `file:///${d.toUpperCase()}:`));
      variants.add(root.replace(/^file:\/\/\/([A-Z]):/, (_m, d: string) => `file:///${d.toLowerCase()}:`));
    }
    this.projectRoots = [...variants];
    const args: Record<string, string> = {};
    this.projectRoots.forEach((root, i) => (args[`arg${i}`] = root));
    await this.invoke('addPubRootDirectories', args);
    const show = await this.vm.call<{ enabled?: string }>(`${INSPECTOR}show`, { isolateId: this.isolateId! });
    return {
      protocolVersion: PROTOCOL_VERSION,
      runtimeVersion: 'flutter-inspector',
      flutterVersion: null,
      dartVersion: null,
      platform: 'basic mode',
      capabilities: [...this.capabilities],
      projectRoots: this.projectRoots,
      mode: show.enabled === 'true' ? 'design' : 'run',
      selection: null,
    };
  }

  async setMode(mode: DesignerMode): Promise<{ mode: DesignerMode }> {
    const result = await this.vm.call<{ enabled?: string }>(`${INSPECTOR}show`, {
      isolateId: this.isolateId!,
      enabled: String(mode === 'design'),
    });
    return { mode: result.enabled === 'true' ? 'design' : 'run' };
  }

  async getTree(): Promise<DesignTree> {
    await this.invoke('disposeGroup', { objectGroup: GROUP }).catch(() => undefined);
    const root = await this.invoke<InspectorNode>('getRootWidgetTree', {
      groupName: GROUP,
      isSummaryTree: 'true',
      withPreviews: 'true',
      fullDetails: 'true',
    });
    this.nodes = new Map();
    this.parents = new Map();
    const occurrences = new Map<string, number>();
    const convert = (n: InspectorNode, parent?: TreeNode): TreeNode[] => {
      const local = n.createdByLocalProject && n.valueId && n.creationLocation;
      if (!local) return (n.children ?? []).flatMap((c) => convert(c, parent));
      const location: SourceLocation = { file: n.creationLocation!.file, line: n.creationLocation!.line, column: n.creationLocation!.column };
      const key = `${location.file}:${location.line}:${location.column}`;
      const occurrence = occurrences.get(key) ?? 0;
      occurrences.set(key, occurrence + 1);
      const node: TreeNode = {
        id: n.valueId!,
        type: n.widgetRuntimeType ?? n.description ?? 'Widget',
        location,
        occurrence,
        label: n.textPreview ? `"${n.textPreview}"` : undefined,
        children: [],
      };
      this.nodes.set(node.id, node);
      this.known.set(node.id, { ...location, occurrence });
      if (parent) this.parents.set(node.id, parent);
      node.children = (n.children ?? []).flatMap((c) => convert(c, node));
      return [node];
    };
    const roots = root ? convert(root) : [];
    this.tree = { fingerprint: this.nodes.size, nodeCount: this.nodes.size, roots };
    return this.tree;
  }

  /**
   * Inspector ids are only valid within their object group, which is
   * recreated on every tree refresh: stale ids are re-resolved by location.
   */
  private async resolveId(target: NodeTarget): Promise<string | undefined> {
    if ('id' in target) {
      if (this.nodes.has(target.id)) return target.id;
      const location = this.known.get(target.id);
      if (!location) return target.id;
      target = location;
    }
    await this.getTree();
    const same = (n: TreeNode) =>
      n.location && sameFile(n.location.file, target.file) && n.location.line === target.line && n.location.column === target.column;
    const matches = [...this.nodes.values()].filter(same);
    const wanted = matches.find((n) => n.occurrence === (target.occurrence ?? 0)) ?? matches[0];
    return wanted?.id;
  }

  private details(node: TreeNode, size?: [number, number] | null): NodeDetails {
    const ancestors: NodeDetails['ancestors'] = [];
    for (let p = this.parents.get(node.id); p; p = this.parents.get(p.id)) ancestors.push({ id: p.id, type: p.type, location: p.location });
    const instances = node.location
      ? [...this.nodes.values()].filter((n) => n.location && n.location.line === node.location!.line && n.location.column === node.location!.column && sameFile(n.location.file, node.location!.file)).length
      : 1;
    return { ...node, instances, widget: node.type, renderObject: null, size: size ?? null, constraints: null, ancestors, childCount: node.children.length };
  }

  private async sizeOf(id: string): Promise<[number, number] | null> {
    try {
      const layout = await this.invoke<{ size?: { width: string; height: string } }>('getLayoutExplorerNode', {
        id,
        groupName: GROUP,
        subtreeDepth: '0',
      });
      return layout?.size ? [Number(layout.size.width), Number(layout.size.height)] : null;
    } catch {
      return null;
    }
  }

  /** The node Flutter's select mode picked (summary tree, local widgets). */
  private async selectedNode(): Promise<NodeDetails | null> {
    const selected = await this.invoke<InspectorNode | null>('getSelectedSummaryWidget', { objectGroup: GROUP });
    if (!selected?.creationLocation) return null;
    await this.getTree();
    const id = await this.resolveId({ ...selected.creationLocation });
    const node = (selected.valueId && this.nodes.get(selected.valueId)) || (id ? this.nodes.get(id) : undefined);
    if (!node) return null;
    return this.details(node, await this.sizeOf(node.id));
  }

  async getNode(target: NodeTarget): Promise<NodeDetails> {
    const id = await this.resolveId(target);
    const node = id ? this.nodes.get(id) : undefined;
    if (!node) throw new RuntimeError('nodeNotFound', 'No widget for that location in the summary tree.');
    return this.details(node, await this.sizeOf(node.id));
  }

  async select(target: NodeTarget, opts: { additive?: boolean } = {}): Promise<NodeDetails | null> {
    if (opts.additive) return this.unsupported('Multi-selection');
    const id = await this.resolveId(target);
    if (!id) return null;
    // The Inspector notifies tools (navigate event) -> onSelectionChanged.
    await this.invoke('setSelectionById', { arg: id, objectGroup: GROUP });
    const node = this.nodes.get(id);
    return node ? this.details(node, await this.sizeOf(id)) : null;
  }

  async selectRelative(direction: 'parent' | 'firstChild' | 'nextSibling' | 'previousSibling'): Promise<NodeDetails | null> {
    const current = await this.selectedNode();
    const node = current ? this.nodes.get(current.id) : undefined;
    if (!node) return null;
    const parent = this.parents.get(node.id);
    const siblings = parent ? parent.children : this.tree?.roots ?? [];
    const index = siblings.indexOf(node);
    const target =
      direction === 'parent' ? parent : direction === 'firstChild' ? node.children[0] : siblings[index + (direction === 'nextSibling' ? 1 : -1)];
    return target ? this.select({ id: target.id }) : null;
  }

  async highlight(): Promise<unknown> {
    return undefined; // The Inspector has no hover API: no-op in basic mode.
  }

  async screenshot(target: NodeTarget, maxSize = 320): Promise<Screenshot> {
    const id = await this.resolveId(target);
    if (!id) return { png: null };
    const png = await this.invoke<string | null>('screenshot', {
      id,
      width: String(maxSize),
      height: String(maxSize),
      margin: '0',
      maxPixelRatio: '1',
      debugPaint: 'false',
    });
    return { png: typeof png === 'string' ? png : null };
  }

  beginPlacement(): Promise<unknown> {
    return this.unsupported('Placing widgets in the app');
  }

  cancelPlacement(): Promise<unknown> {
    return Promise.resolve();
  }

  renderPreview(): Promise<Screenshot & { available?: boolean }> {
    return Promise.resolve({ png: null, available: false });
  }

  setViewport(): Promise<unknown> {
    return this.unsupported('Viewport emulation');
  }

  async setInspectorSync(): Promise<unknown> {
    // Basic mode: the selection already is the Inspector's.
    return null;
  }

  getTheme(): Promise<Record<string, any> | null> {
    return Promise.resolve(null);
  }

  simulatePointer(): Promise<unknown> {
    return this.unsupported('Pointer simulation');
  }

  dispose(): void {
    void this.invoke('disposeGroup', { objectGroup: GROUP }).catch(() => undefined);
    while (this.subscriptions.length) this.subscriptions.pop()?.dispose();
    for (const e of this.emitters) e.dispose();
  }
}

function sameFile(a: string, b: string): boolean {
  const norm = (u: string) => decodeURI(u).replace(/^file:\/\/\/([A-Za-z]):/, (_m, d: string) => `file:///${d.toLowerCase()}:`);
  return norm(a) === norm(b);
}

/** `file:` URI for a project root path. */
export function rootUri(path: string): string {
  return pathToFileURL(path.endsWith('/') || path.endsWith('\\') ? path : `${path}/`).toString();
}
