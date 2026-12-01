import { Disposable, Event } from '../events';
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
  Screenshot,
  SelectionChangedEvent,
  SourceLocation,
  ViewportConfig,
} from './protocol';

export type NodeTarget = { id: string } | (SourceLocation & { occurrence?: number });

/** Which backend drives the running app. */
export type RuntimeKind =
  /** flutter_designer_runtime: full design surface (overlay, drop, viewport…). */
  | 'designer'
  /** Plain debug app: Flutter Inspector extensions only (basic mode). */
  | 'inspector'
  /** No app: the source code itself (properties follow the editor cursor). */
  | 'source';

/**
 * What the design session needs from the running app (Dependency
 * Inversion): implemented by the full designer runtime and by the
 * Inspector-only basic mode. Unsupported operations reject with
 * `RuntimeError('unsupported', …)`; [capabilities] lets UIs hide them.
 */
export interface DesignerRuntime extends Disposable {
  readonly kind: RuntimeKind;
  readonly capabilities: ReadonlySet<string>;
  readonly currentIsolateId: string | undefined;
  readonly isReady: boolean;

  readonly onRuntimeReady: Event<{ isolateId: string; restarted: boolean }>;
  readonly onSelectionChanged: Event<SelectionChangedEvent>;
  readonly onModeChanged: Event<{ mode: DesignerMode; reason?: string }>;
  readonly onTreeChanged: Event<{ fingerprint: number }>;
  readonly onDropRequested: Event<DropRequestedEvent>;
  readonly onMoveRequested: Event<MoveRequestedEvent>;
  readonly onActionRequested: Event<ActionRequestedEvent>;
  readonly onReassembled: Event<{ selection: NodeRef | null }>;
  /** Component Session only: the hosted component threw (§36). */
  readonly onComponentError: Event<ComponentErrorEvent>;
  readonly onDisconnected: Event<void>;

  attach(): Promise<boolean>;
  waitUntilReady(timeoutMs: number): Promise<void>;
  handshake(projectRoots: string[]): Promise<HandshakeResult>;
  setMode(mode: DesignerMode): Promise<{ mode: DesignerMode }>;
  getTree(): Promise<DesignTree>;
  getNode(target: NodeTarget): Promise<NodeDetails>;
  select(target: NodeTarget, opts?: { additive?: boolean }): Promise<NodeDetails | null>;
  selectRelative(direction: 'parent' | 'firstChild' | 'nextSibling' | 'previousSibling'): Promise<NodeDetails | null>;
  highlight(target: NodeTarget | null): Promise<unknown>;
  beginPlacement(token: string, label: string): Promise<unknown>;
  cancelPlacement(): Promise<unknown>;
  screenshot(target: NodeTarget, maxSize?: number): Promise<Screenshot>;
  renderPreview(id: string, maxSize?: number): Promise<Screenshot & { available?: boolean }>;
  setViewport(config: ViewportConfig | null): Promise<unknown>;
  getTheme(): Promise<Record<string, any> | null>;
  /** Announce designer selections to the Flutter Inspector (while it is shown). */
  setInspectorSync(announce: boolean): Promise<unknown>;
  simulatePointer(kind: 'tap' | 'hover' | 'drag', x: number, y: number, to?: { x: number; y: number }): Promise<unknown>;
}

/** Structured error returned by a runtime (`{code, message}`). */
export class RuntimeError extends Error {
  constructor(readonly code: string, message: string) {
    super(message);
  }
}
