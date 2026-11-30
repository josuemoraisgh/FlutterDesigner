import { Emitter } from '../events';

/** Location of the widget to select when an entry is (un)done. */
export interface AnchorRef {
  path: string;
  line: number;
  column: number;
  occurrence?: number;
}

/** One semantic design edit (whole-file snapshots keep undo exact and cheap). */
export interface HistoryEntry {
  label: string;
  path: string;
  before: string;
  after: string;
  /** Selection before the edit (restored on undo). */
  selectionBefore?: AnchorRef;
  /** Selection after the edit (restored on redo). */
  selectionAfter?: AnchorRef;
  /** Consecutive edits with the same key within the window merge (sliders). */
  coalesceKey?: string;
  time: number;
}

/**
 * Undo/redo stack of semantic edits with coalescing: dragging a width slider
 * from 100 to 300 produces one entry, not hundreds.
 */
export class EditHistory {
  private readonly undoStack: HistoryEntry[] = [];
  private readonly redoStack: HistoryEntry[] = [];
  private readonly changed = new Emitter<void>();
  readonly onDidChange = this.changed.event;

  constructor(private readonly coalesceWindowMs = 1500, private readonly limit = 200) {}

  get canUndo(): boolean {
    return this.undoStack.length > 0;
  }

  get canRedo(): boolean {
    return this.redoStack.length > 0;
  }

  peekUndo(): HistoryEntry | undefined {
    return this.undoStack[this.undoStack.length - 1];
  }

  peekRedo(): HistoryEntry | undefined {
    return this.redoStack[this.redoStack.length - 1];
  }

  push(entry: HistoryEntry): void {
    const last = this.peekUndo();
    if (
      last &&
      entry.coalesceKey !== undefined &&
      last.coalesceKey === entry.coalesceKey &&
      last.path === entry.path &&
      last.after === entry.before &&
      entry.time - last.time <= this.coalesceWindowMs
    ) {
      this.undoStack[this.undoStack.length - 1] = { ...last, after: entry.after, selectionAfter: entry.selectionAfter, time: entry.time };
    } else {
      this.undoStack.push(entry);
      if (this.undoStack.length > this.limit) this.undoStack.shift();
    }
    this.redoStack.length = 0;
    this.changed.fire();
  }

  /** Moves the top undo entry to the redo stack (call after applying it). */
  commitUndo(): HistoryEntry | undefined {
    const entry = this.undoStack.pop();
    if (entry) this.redoStack.push(entry);
    this.changed.fire();
    return entry;
  }

  commitRedo(): HistoryEntry | undefined {
    const entry = this.redoStack.pop();
    if (entry) this.undoStack.push({ ...entry, coalesceKey: undefined });
    this.changed.fire();
    return entry;
  }

  /** Drops entries for [path] (its content diverged, e.g. edited by hand). */
  invalidate(path: string): void {
    const keep = (e: HistoryEntry) => e.path !== path;
    const u = this.undoStack.filter(keep);
    const r = this.redoStack.filter(keep);
    this.undoStack.splice(0, this.undoStack.length, ...u);
    this.redoStack.splice(0, this.redoStack.length, ...r);
    this.changed.fire();
  }

  clear(): void {
    this.undoStack.length = 0;
    this.redoStack.length = 0;
    this.changed.fire();
  }
}
