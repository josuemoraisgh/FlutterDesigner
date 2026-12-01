import { CodeEngine } from '../engine/codeEngine';
import { Disposable, Emitter, Event } from '../events';
import { DocumentStore } from '../session/ports';
import { fileURLToPath, pathToFileURL } from 'url';
import { DesignerRuntime, NodeTarget, RuntimeError, RuntimeKind } from './designerRuntime';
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
  TreeNode,
  ViewportConfig,
} from './protocol';

interface OutlineNode {
  className: string;
  displayName?: string;
  line: number;
  column: number;
  offset: number;
  end: number;
  children: OutlineNode[];
}

/**
 * No app at all: the code is the design surface. Selection follows the
 * editor cursor (the innermost widget constructor around it), the tree is
 * the file's widget outline, and edits go through the same session —
 * engine, transaction, undo — without a reload. Lets the properties panel
 * work on any Flutter file before (or without) running anything (official
 * tools plan, phase 6). Everything that needs pixels is unsupported.
 */
export class SourceRuntime implements DesignerRuntime {
  readonly kind: RuntimeKind = 'source';
  readonly capabilities: ReadonlySet<string> = new Set<string>(['source']);
  readonly currentIsolateId = undefined;
  readonly isReady = true;

  private readonly selectionEmitter = new Emitter<SelectionChangedEvent>();
  private readonly treeEmitter = new Emitter<{ fingerprint: number }>();
  private readonly never = new Emitter<any>();
  private file: string | undefined;
  private nodes = new Map<string, { node: OutlineNode; parents: OutlineNode[] }>();
  private selected: NodeDetails | null = null;

  readonly onRuntimeReady: Event<{ isolateId: string; restarted: boolean }> = this.never.event;
  readonly onSelectionChanged: Event<SelectionChangedEvent> = this.selectionEmitter.event;
  readonly onModeChanged: Event<{ mode: DesignerMode; reason?: string }> = this.never.event;
  readonly onTreeChanged: Event<{ fingerprint: number }> = this.treeEmitter.event;
  readonly onDropRequested: Event<DropRequestedEvent> = this.never.event;
  readonly onMoveRequested: Event<MoveRequestedEvent> = this.never.event;
  readonly onActionRequested: Event<ActionRequestedEvent> = this.never.event;
  readonly onReassembled: Event<{ selection: NodeRef | null }> = this.never.event;
  readonly onComponentError: Event<ComponentErrorEvent> = this.never.event;
  readonly onDisconnected: Event<void> = this.never.event;

  constructor(
    private readonly engine: CodeEngine,
    private readonly documents: DocumentStore,
  ) {}

  /**
   * The editor cursor moved: select the innermost widget constructor
   * around [offset] in [file] (null when the cursor is outside any).
   */
  async selectAtCursor(file: string, offset: number): Promise<NodeDetails | null> {
    const changed = file !== this.file;
    this.file = file;
    const tree = await this.outline(file);
    if (changed) this.treeEmitter.fire({ fingerprint: tree.fingerprint });
    let best: { node: OutlineNode; parents: OutlineNode[] } | undefined;
    for (const entry of this.nodes.values()) {
      if (offset < entry.node.offset || offset > entry.node.end) continue;
      if (!best || entry.node.end - entry.node.offset < best.node.end - best.node.offset) best = entry;
    }
    const node = best ? this.details(file, best.node, best.parents) : null;
    if (node?.id !== this.selected?.id) {
      this.selected = node;
      this.selectionEmitter.fire({ reason: 'ide', node, additional: [] });
    }
    return node;
  }

  private async outline(file: string): Promise<DesignTree> {
    const content = await this.documents.read(file);
    const outline = (await this.engine.outline(file, content)) as { roots?: OutlineNode[] };
    this.nodes = new Map();
    const convert = (n: OutlineNode, parents: OutlineNode[]): TreeNode => {
      const id = this.idOf(file, n);
      this.nodes.set(id, { node: n, parents });
      return {
        id,
        type: n.className,
        location: { file: pathToFileUri(file), line: n.line, column: n.column },
        occurrence: 0,
        children: n.children.map((c) => convert(c, [n, ...parents])),
      };
    };
    const roots = (outline.roots ?? []).map((r) => convert(r, []));
    return { fingerprint: hash(content), nodeCount: this.nodes.size, roots };
  }

  private idOf(file: string, n: OutlineNode): string {
    return `${file}:${n.line}:${n.column}`;
  }

  private details(file: string, n: OutlineNode, parents: OutlineNode[]): NodeDetails {
    return {
      id: this.idOf(file, n),
      type: n.className,
      location: { file: pathToFileUri(file), line: n.line, column: n.column },
      occurrence: 0,
      instances: 0,
      widget: n.displayName ?? n.className,
      ancestors: parents.map((p) => ({ id: this.idOf(file, p), type: p.className, location: { file: pathToFileUri(file), line: p.line, column: p.column } })),
      childCount: n.children.length,
    };
  }

  async attach(): Promise<boolean> {
    return true;
  }

  async waitUntilReady(): Promise<void> {}

  async handshake(projectRoots: string[]): Promise<HandshakeResult> {
    return {
      protocolVersion: PROTOCOL_VERSION,
      runtimeVersion: 'source',
      platform: 'source',
      capabilities: [...this.capabilities],
      projectRoots,
      mode: 'run',
      selection: this.selected,
      session: { kind: 'application' },
    };
  }

  async setMode(): Promise<{ mode: DesignerMode }> {
    return { mode: 'run' };
  }

  async getTree(): Promise<DesignTree> {
    if (!this.file) return { fingerprint: 0, nodeCount: 0, roots: [] };
    return this.outline(this.file);
  }

  async getNode(target: NodeTarget): Promise<NodeDetails> {
    const node = await this.resolve(target);
    if (!node) throw new RuntimeError('nodeNotFound', 'No widget constructor there.');
    return node;
  }

  async select(target: NodeTarget): Promise<NodeDetails | null> {
    const node = await this.resolve(target);
    if (node?.id !== this.selected?.id || node) {
      this.selected = node;
      this.selectionEmitter.fire({ reason: 'ide', node, additional: [] });
    }
    return node;
  }

  private async resolve(target: NodeTarget): Promise<NodeDetails | null> {
    if ('id' in target) {
      const entry = this.nodes.get(target.id);
      return entry && this.file ? this.details(this.file, entry.node, entry.parents) : null;
    }
    const file = fileUriToPath(target.file);
    this.file = file;
    await this.outline(file);
    for (const entry of this.nodes.values()) {
      if (entry.node.line === target.line && entry.node.column === target.column) return this.details(file, entry.node, entry.parents);
    }
    return null;
  }

  async selectRelative(direction: 'parent' | 'firstChild' | 'nextSibling' | 'previousSibling'): Promise<NodeDetails | null> {
    const current = this.selected && this.nodes.get(this.selected.id);
    if (!current || !this.file) return null;
    let next: OutlineNode | undefined;
    if (direction === 'parent') next = current.parents[0];
    if (direction === 'firstChild') next = current.node.children[0];
    if (direction === 'nextSibling' || direction === 'previousSibling') {
      const siblings = current.parents[0]?.children ?? [];
      const i = siblings.indexOf(current.node);
      next = siblings[direction === 'nextSibling' ? i + 1 : i - 1];
    }
    return next ? this.select({ id: this.idOf(this.file, next) }) : null;
  }

  async highlight(): Promise<unknown> {
    return null;
  }

  beginPlacement(): Promise<unknown> {
    return this.unsupported('Inserting by clicking in the app');
  }

  async cancelPlacement(): Promise<unknown> {
    return null;
  }

  screenshot(): Promise<Screenshot> {
    return this.unsupported('Live previews');
  }

  renderPreview(): Promise<Screenshot & { available?: boolean }> {
    return this.unsupported('Palette previews');
  }

  setViewport(_config: ViewportConfig | null): Promise<unknown> {
    return this.unsupported('Viewport emulation');
  }

  async getTheme(): Promise<Record<string, any> | null> {
    return null;
  }

  async setInspectorSync(): Promise<unknown> {
    return null;
  }

  simulatePointer(): Promise<unknown> {
    return this.unsupported('Pointer simulation');
  }

  private unsupported(feature: string): Promise<never> {
    return Promise.reject(new RuntimeError('unsupported', `${feature} needs a running app. Start a design session or run the component.`));
  }

  dispose(): void {
    for (const e of [this.selectionEmitter, this.treeEmitter, this.never]) e.dispose();
  }
}

function hash(text: string): number {
  let h = 0;
  for (let i = 0; i < text.length; i++) h = (Math.imul(h, 31) + text.charCodeAt(i)) | 0;
  return h;
}

const pathToFileUri = (path: string): string => pathToFileURL(path).toString();
const fileUriToPath = (uri: string): string => (uri.startsWith('file:') ? fileURLToPath(uri) : uri);

export type { Disposable };
