/**
 * Flutter Designer runtime protocol v1 (IDE side).
 *
 * Mirrors packages/flutter_designer_runtime/lib/src/protocol.dart; the test
 * suite checks both files agree on version and method names.
 */
export const PROTOCOL_VERSION = '1.0.0';
export const PROTOCOL_MAJOR = 1;
export const EXTENSION_PREFIX = 'ext.flutter_designer.';
export const EVENT_PREFIX = 'flutter_designer.';

export const Methods = {
  handshake: 'handshake',
  ping: 'ping',
  setProjectRoots: 'setProjectRoots',
  setMode: 'setMode',
  getState: 'getState',
  getTree: 'getTree',
  getNode: 'getNode',
  select: 'select',
  selectRelative: 'selectRelative',
  clearSelection: 'clearSelection',
  highlight: 'highlight',
  beginPlacement: 'beginPlacement',
  cancelPlacement: 'cancelPlacement',
  simulatePointer: 'simulatePointer',
  screenshot: 'screenshot',
  renderPreview: 'renderPreview',
  setViewport: 'setViewport',
  getTheme: 'getTheme',
  setInspectorSync: 'setInspectorSync',
} as const;

export const Events = {
  ready: 'ready',
  modeChanged: 'modeChanged',
  selectionChanged: 'selectionChanged',
  treeChanged: 'treeChanged',
  dropRequested: 'dropRequested',
  moveRequested: 'moveRequested',
  actionRequested: 'actionRequested',
  reassembled: 'reassembled',
  componentError: 'componentError',
} as const;

/** Application Session (the app's main) or Component Session (one widget in isolation). */
export interface SessionInfo {
  kind: 'application' | 'component';
  component?: string;
  /** Component Session: isolated host, or inside the app's own context. */
  context?: 'isolated' | 'application';
}

/** A previewed component threw while building. */
export interface ComponentErrorEvent {
  component: string;
  message: string;
  library?: string | null;
  stack?: string | null;
}

export type DesignerMode = 'run' | 'design';

export interface SourceLocation {
  /** `file:` URI. */
  file: string;
  /** 1-based. */
  line: number;
  /** 1-based. */
  column: number;
}

/** Reference to a runtime design node. */
export interface NodeRef {
  id: string;
  type: string;
  location: SourceLocation | null;
  occurrence: number;
}

export interface TreeNode extends NodeRef {
  label?: string;
  children: TreeNode[];
}

export interface DesignTree {
  fingerprint: number;
  nodeCount: number;
  roots: TreeNode[];
}

export interface NodeDetails extends NodeRef {
  /** Number of runtime nodes created by the same source location. */
  instances: number;
  label?: string | null;
  widget: string;
  renderObject?: string | null;
  size?: [number, number] | null;
  constraints?: string | null;
  rect?: [number, number, number, number];
  ancestors: { id: string; type: string; location: SourceLocation | null }[];
  childCount: number;
}

export interface HandshakeResult {
  protocolVersion: string;
  runtimeVersion: string;
  session?: SessionInfo;
  flutterVersion?: string | null;
  dartVersion?: string | null;
  platform: string;
  capabilities: string[];
  projectRoots: string[];
  mode: DesignerMode;
  selection: NodeDetails | null;
}

export interface DropTargetRef {
  kind: 'list' | 'into';
  parent: NodeRef;
  before: NodeRef | null;
  after: NodeRef | null;
  axis: 'horizontal' | 'vertical' | null;
  /** Drop point relative to the parent (z-ordered containers such as Stack). */
  position?: { x: number; y: number };
}

export interface SelectionChangedEvent {
  /** `inspector`: selected in the Flutter Inspector (DevTools). */
  reason: 'pointer' | 'keyboard' | 'ide' | 'reload' | 'inspector';
  node: NodeDetails | null;
  /** Multi-selection (Shift+click), besides [node]. */
  additional?: NodeRef[];
}

/** Emulated device; all fields optional (absent = real window value). */
export interface ViewportConfig {
  width?: number;
  height?: number;
  devicePixelRatio?: number;
  textScale?: number;
  brightness?: 'light' | 'dark';
}

export interface DropRequestedEvent {
  token: string;
  label: string;
  target: DropTargetRef;
}

export interface MoveRequestedEvent {
  node: NodeRef;
  target: DropTargetRef;
  /** The node is already a direct child of the target Stack. */
  withinStack?: boolean;
}

export interface Screenshot {
  png: string | null;
  width?: number;
  height?: number;
  logicalSize?: [number, number];
}

export type DesignerAction =
  | 'delete'
  | 'duplicate'
  | 'undo'
  | 'redo'
  | 'openSource'
  | 'primaryEdit'
  | 'moveUp'
  | 'moveDown'
  | 'toggleMode'
  | 'copy'
  | 'cut'
  | 'paste';

export interface ActionRequestedEvent {
  action: DesignerAction;
  node: NodeRef | null;
}

/** Thrown when the runtime and IDE protocol majors differ. */
export class IncompatibleProtocolError extends Error {}

export function isCompatible(version: string): boolean {
  return Number.parseInt(version.split('.')[0] ?? '', 10) === PROTOCOL_MAJOR;
}
