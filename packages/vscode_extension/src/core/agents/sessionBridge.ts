import * as fs from 'fs';
import * as path from 'path';
import { Disposable } from '../events';
import type { RuntimeKind } from '../runtime/designerRuntime';
import { DesignSession, locationToPath } from '../session/designSession';

/** Where the snapshot lives, relative to the project root (read by the engine's MCP server). */
export const SESSION_SNAPSHOT_PATH = path.join('.dart_tool', 'flutter_designer', 'session.json');

/** What agents may know about the live design session (schema 1). */
export interface SessionSnapshot {
  schema: 1;
  active: boolean;
  updatedAt: string;
  projectRoot: string;
  vmServiceUri?: string;
  runtime?: RuntimeKind;
  mode?: string;
  selection?: {
    file: string;
    line: number;
    column: number;
    widget: string;
    additional: { file: string; line: number; column: number; widget: string }[];
  } | null;
  /** Files with unsaved editor changes: agents must not overwrite them. */
  dirtyFiles: string[];
}

/** What the bridge observes (interface segregation: not the whole session). */
export type ObservableSession = Pick<DesignSession, 'selection' | 'mode' | 'onDidChangeSelection' | 'onDidChangeMode'>;

/** Port: where snapshots are published. */
export interface SnapshotSink {
  write(snapshot: SessionSnapshot): void;
}

/** Writes the snapshot atomically under the project's `.dart_tool` (git-ignored by Flutter projects). */
export class FileSnapshotSink implements SnapshotSink {
  constructor(private readonly projectRoot: string) {}

  write(snapshot: SessionSnapshot): void {
    const file = path.join(this.projectRoot, SESSION_SNAPSHOT_PATH);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    const temp = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(temp, JSON.stringify(snapshot, null, 2));
    fs.renameSync(temp, file);
  }
}

/**
 * Publishes the live session (VM service, mode, the user's selection, dirty
 * files) for AI agents, so "this widget" in a prompt means what the user is
 * pointing at. Marks the session inactive when disposed.
 */
export class SessionBridge implements Disposable {
  private readonly subscriptions: Disposable[] = [];
  private timer: NodeJS.Timeout | undefined;
  private disposed = false;

  constructor(
    private readonly session: ObservableSession,
    private readonly sink: SnapshotSink,
    private readonly info: { projectRoot: string; vmServiceUri: string; runtime: RuntimeKind },
    private readonly dirtyFiles: () => string[] = () => [],
  ) {
    this.subscriptions.push(
      session.onDidChangeSelection(() => this.schedule()),
      session.onDidChangeMode(() => this.schedule()),
    );
    this.publish();
  }

  /** Re-publishes soon (e.g. when editor dirty state changed). */
  schedule(delay = 80): void {
    if (this.disposed) return;
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => this.publish(), delay);
  }

  snapshot(active = true): SessionSnapshot {
    const s = this.session.selection;
    const widget = (node: { type: string; location: { file: string; line: number; column: number } | null }) =>
      node.location ? { file: locationToPath(node.location), line: node.location.line, column: node.location.column, widget: node.type } : undefined;
    const primary = s ? widget(s.node) : undefined;
    return {
      schema: 1,
      active,
      updatedAt: new Date().toISOString(),
      projectRoot: this.info.projectRoot,
      vmServiceUri: active ? this.info.vmServiceUri : undefined,
      runtime: this.info.runtime,
      mode: this.session.mode,
      selection: primary
        ? { ...primary, additional: s!.additional.map(widget).filter((w): w is NonNullable<typeof w> => !!w) }
        : null,
      dirtyFiles: active ? this.dirtyFiles() : [],
    };
  }

  private publish(): void {
    this.timer = undefined;
    try {
      this.sink.write(this.snapshot(!this.disposed));
    } catch {
      // Publishing is best effort: the designer works without it.
    }
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    if (this.timer) clearTimeout(this.timer);
    for (const s of this.subscriptions) s.dispose();
    try {
      this.sink.write(this.snapshot(false));
    } catch {
      // ignore
    }
  }
}
