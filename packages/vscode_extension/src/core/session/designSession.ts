import { fileURLToPath, pathToFileURL } from 'url';
import { BindingCandidate, CodeEngine, CopiedWidget, EditResult, StateActionInfo, WidgetDescription } from '../engine/codeEngine';
import { RpcError } from '../engine/framedJsonRpc';
import { Disposable, Emitter } from '../events';
import { AnchorRef, EditHistory } from '../history/editHistory';
import { Logger, describeError } from '../logger';
import { ReloadCoordinator } from '../reload/hotReload';
import {
  ActionRequestedEvent,
  DesignTree,
  DesignerMode,
  DropRequestedEvent,
  MoveRequestedEvent,
  NodeDetails,
  NodeRef,
  SourceLocation,
  ViewportConfig,
  SessionInfo,
} from '../runtime/protocol';
import { DesignerRuntime, NodeTarget } from '../runtime/designerRuntime';
import { DocumentStore, UserInteraction } from './ports';

export interface SessionDeps {
  runtime: DesignerRuntime;
  engine: CodeEngine;
  documents: DocumentStore;
  reload: ReloadCoordinator;
  history: EditHistory;
  ui: UserInteraction;
  logger: Logger;
  projectRoot: string;
}

export interface SelectionState {
  node: NodeDetails;
  path: string;
  description?: WidgetDescription;
  error?: string;
  /** Multi-selection (besides [node]). */
  additional: NodeRef[];
  /** Property/event names shared by every selected widget (multi-selection). */
  common?: string[];
}

export interface EditOptions {
  coalesceKey?: string;
  /** Node to reselect if the engine returns no anchor. */
  reselect?: AnchorRef;
  /** Suppress user-facing error popups (caller handles them). */
  quiet?: boolean;
}

export type EditOutcome = { status: 'applied'; label: string } | { status: 'skipped' | 'failed'; reason: string };

export function locationToPath(location: SourceLocation): string {
  return fileURLToPath(location.file);
}

export function pathToFileUri(path: string): string {
  return pathToFileURL(path).toString();
}

/**
 * The design session: one connected app + code engine + documents.
 *
 * Owns the closed loop
 *   runtime selection → source location → AST description → semantic edit →
 *   validation (engine) → document replace + save → hot reload → reselect.
 * It contains no VS Code API: views and commands observe its events.
 */
export class DesignSession implements Disposable {
  private readonly disposables: Disposable[] = [];
  private editQueue: Promise<unknown> = Promise.resolve();
  private treeRefreshTimer: NodeJS.Timeout | undefined;
  private _mode: DesignerMode = 'run';
  private _info: SessionInfo = { kind: 'application' };
  private _selection: SelectionState | undefined;
  private _tree: DesignTree | undefined;
  private selectionToken = 0;
  private clipboard: CopiedWidget | undefined;

  private readonly modeEmitter = new Emitter<DesignerMode>();
  private readonly selectionEmitter = new Emitter<SelectionState | undefined>();
  private readonly treeEmitter = new Emitter<DesignTree | undefined>();
  private readonly editEmitter = new Emitter<{ label: string; path: string }>();
  private readonly busyEmitter = new Emitter<boolean>();
  private readonly restartEmitter = new Emitter<void>();
  private readonly viewportEmitter = new Emitter<ViewportConfig | null>();
  readonly onDidChangeViewport = this.viewportEmitter.event;

  readonly onDidChangeMode = this.modeEmitter.event;
  readonly onDidChangeSelection = this.selectionEmitter.event;
  readonly onDidChangeTree = this.treeEmitter.event;
  readonly onDidEdit = this.editEmitter.event;
  readonly onBusy = this.busyEmitter.event;
  readonly onDidRestart = this.restartEmitter.event;

  constructor(private readonly deps: SessionDeps) {}

  get mode(): DesignerMode {
    return this._mode;
  }

  get projectRoot(): string {
    return this.deps.projectRoot;
  }

  /** Application Session or Component Session (one component in isolation). */
  get info(): SessionInfo {
    return this._info;
  }

  get selection(): SelectionState | undefined {
    return this._selection;
  }

  get tree(): DesignTree | undefined {
    return this._tree;
  }

  get history(): EditHistory {
    return this.deps.history;
  }

  get runtime(): DesignerRuntime {
    return this.deps.runtime;
  }

  get engine(): CodeEngine {
    return this.deps.engine;
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  async start(): Promise<void> {
    const { runtime } = this.deps;
    this.disposables.push(
      runtime.onSelectionChanged((e) => void this.handleSelection(e.node, e.additional ?? [])),
      runtime.onModeChanged((e) => this.setLocalMode(e.mode)),
      runtime.onTreeChanged(() => this.scheduleTreeRefresh()),
      runtime.onReassembled(() => this.scheduleTreeRefresh()),
      runtime.onDropRequested((e) => void this.handleDrop(e)),
      runtime.onMoveRequested((e) => void this.handleMove(e)),
      runtime.onActionRequested((e) => void this.handleAction(e)),
      runtime.onRuntimeReady((e) => {
        if (e.restarted) void this.restoreAfterRestart();
      }),
    );
    await this.connectRuntime();
  }

  private async connectRuntime(): Promise<void> {
    const handshake = await this.deps.runtime.handshake([pathToFileUri(this.deps.projectRoot)]);
    this.deps.logger.info(
      `Runtime ${handshake.runtimeVersion} (protocol ${handshake.protocolVersion}, Flutter ${handshake.flutterVersion ?? '?'}, ` +
        `Dart ${handshake.dartVersion ?? '?'}, ${handshake.platform}).`,
    );
    this._info = handshake.session ?? { kind: 'application' };
    this.setLocalMode(handshake.mode);
    await this.refreshTree();
    if (handshake.selection) await this.handleSelection(handshake.selection);
  }

  private async restoreAfterRestart(): Promise<void> {
    const mode = this._mode;
    const previous = this._selection?.node.location;
    try {
      await this.connectRuntime();
      if (mode !== this._mode) await this.setMode(mode);
      if (this._viewport) await this.deps.runtime.setViewport(this._viewport);
      if (previous) await this.deps.runtime.select({ ...previous, occurrence: this._selection?.node.occurrence ?? 0 });
      this.restartEmitter.fire();
    } catch (error) {
      this.deps.logger.error('Could not restore the session after restart', error);
    }
  }

  dispose(): void {
    if (this.treeRefreshTimer) clearTimeout(this.treeRefreshTimer);
    while (this.disposables.length) this.disposables.pop()?.dispose();
    for (const e of [this.modeEmitter, this.selectionEmitter, this.treeEmitter, this.editEmitter, this.busyEmitter, this.restartEmitter]) {
      e.dispose();
    }
  }

  // ---------------------------------------------------------------------------
  // Mode, tree, selection
  // ---------------------------------------------------------------------------

  private setLocalMode(mode: DesignerMode): void {
    if (mode === this._mode) return;
    this._mode = mode;
    this.modeEmitter.fire(mode);
  }

  async setMode(mode: DesignerMode): Promise<void> {
    const result = await this.deps.runtime.setMode(mode);
    this.setLocalMode(result.mode);
  }

  toggleMode(): Promise<void> {
    return this.setMode(this._mode === 'design' ? 'run' : 'design');
  }

  private scheduleTreeRefresh(): void {
    if (this.treeRefreshTimer) clearTimeout(this.treeRefreshTimer);
    this.treeRefreshTimer = setTimeout(() => void this.refreshTree(), 150);
  }

  async refreshTree(): Promise<DesignTree | undefined> {
    try {
      this._tree = await this.deps.runtime.getTree();
    } catch (error) {
      this.deps.logger.warn(`Could not read the widget tree: ${describeError(error)}`);
      this._tree = undefined;
    }
    this.treeEmitter.fire(this._tree);
    return this._tree;
  }

  select(target: NodeTarget): Promise<NodeDetails | null> {
    return this.deps.runtime.select(target);
  }

  async selectRelative(direction: 'parent' | 'firstChild' | 'nextSibling' | 'previousSibling'): Promise<void> {
    await this.deps.runtime.selectRelative(direction);
  }

  highlight(target: NodeTarget | null): Promise<unknown> {
    return this.deps.runtime.highlight(target);
  }

  /** Re-reads the description of the current selection (after edits). */
  async refreshSelection(): Promise<void> {
    if (this._selection) await this.handleSelection(this._selection.node);
  }

  private async handleSelection(node: NodeDetails | null, additional: NodeRef[] = []): Promise<void> {
    const token = ++this.selectionToken;
    if (!node || !node.location) {
      this._selection = undefined;
      this.selectionEmitter.fire(undefined);
      return;
    }
    const path = locationToPath(node.location);
    const state: SelectionState = { node, path, additional: additional.filter((n) => n.location) };
    try {
      const content = await this.deps.documents.read(path);
      state.description = await this.deps.engine.describeWidget(path, content, {
        line: node.location.line,
        column: node.location.column,
      });
    } catch (error) {
      state.error = describeError(error);
      this.deps.logger.warn(`Could not describe ${node.type}: ${state.error}`);
    }
    if (state.description && state.additional.length) {
      state.common = await this.commonMembers(state.description, state.additional);
    }
    if (token !== this.selectionToken) return; // A newer selection won.
    this._selection = state;
    this.selectionEmitter.fire(state);
  }

  /** Names of properties/events every selected widget has (same type). */
  private async commonMembers(primary: WidgetDescription, others: NodeRef[]): Promise<string[]> {
    const signature = (d: WidgetDescription) =>
      new Set([...d.properties, ...d.events].map((p) => `${p.name}:${p.type}`));
    let common = signature(primary);
    for (const other of others) {
      try {
        const path = locationToPath(other.location!);
        const d = await this.deps.engine.describeWidget(path, await this.deps.documents.read(path), {
          line: other.location!.line,
          column: other.location!.column,
        });
        const sig = signature(d);
        common = new Set([...common].filter((s) => sig.has(s)));
      } catch {
        return [];
      }
    }
    return [...common].map((s) => s.substring(0, s.indexOf(':')));
  }

  private selectionAnchor(): AnchorRef | undefined {
    const node = this._selection?.node;
    if (!node?.location) return undefined;
    return { path: locationToPath(node.location), line: node.location.line, column: node.location.column, occurrence: node.occurrence };
  }

  private requireSelection(): SelectionState {
    if (!this._selection) throw new Error('Select a widget first.');
    return this._selection;
  }

  private targetOf(node: { location: SourceLocation | null }): { line: number; column: number } {
    if (!node.location) throw new Error('This widget has no source location.');
    return { line: node.location.line, column: node.location.column };
  }

  // ---------------------------------------------------------------------------
  // Edits
  // ---------------------------------------------------------------------------

  setProperty(
    name: string,
    value: Record<string, unknown>,
    opts: { overwriteExpression?: boolean; path?: string[] } = {},
  ): Promise<EditOutcome> {
    const s = this.requireSelection();
    if (s.additional.length) return this.setPropertyOnAll(name, value, opts);
    const target = this.targetOf(s.node);
    const path = opts.path ?? [];
    return this.applyEdit(
      s.path,
      'setProperty',
      { target, name, path, value, overwriteExpression: opts.overwriteExpression },
      { coalesceKey: `${s.path}:${target.line}:${target.column}:${[...path, name].join('.')}` },
    );
  }

  /** Multi-selection: one transaction (and undo step) per source file. */
  private async setPropertyOnAll(
    name: string,
    value: Record<string, unknown>,
    opts: { overwriteExpression?: boolean; path?: string[] },
  ): Promise<EditOutcome> {
    const s = this.requireSelection();
    const byFile = new Map<string, { line: number; column: number }[]>();
    for (const node of [s.node, ...s.additional]) {
      const file = locationToPath(node.location!);
      byFile.set(file, [...(byFile.get(file) ?? []), this.targetOf(node)]);
    }
    let last: EditOutcome = { status: 'skipped', reason: 'No change' };
    for (const [file, targets] of byFile) {
      last = await this.applyEdit(file, 'setPropertyMany', {
        targets,
        name,
        path: opts.path ?? [],
        value,
        overwriteExpression: opts.overwriteExpression,
      });
      if (last.status === 'failed') return last;
    }
    return last;
  }

  /** Adds/removes a widget from the multi-selection. */
  async toggleInSelection(target: NodeTarget): Promise<void> {
    await this.deps.runtime.select(target, { additive: true });
  }

  /** Common event actions (navigate/snackbar/dialog/pop/state) as plain Dart. */
  setEventAction(event: string, action: Record<string, unknown>): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'setEventAction', { target: this.targetOf(s.node), name: event, action });
  }

  /** Values the selected widget's property can be bound to (§20). */
  async bindingCandidates(name: string, path: string[] = []): Promise<{ type: string; candidates: BindingCandidate[] }> {
    const s = this.requireSelection();
    return this.deps.engine.bindings(s.path, await this.deps.documents.read(s.path), this.targetOf(s.node), name, path);
  }

  /** Binds a property to a candidate listed by [bindingCandidates]. */
  bindProperty(name: string, candidate: string, path: string[] = []): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'bindProperty', { target: this.targetOf(s.node), name, path, candidate });
  }

  /** State-management actions (setState, ValueNotifier, provider, bloc, Riverpod) for the selected widget's events. */
  async stateActions(): Promise<StateActionInfo[]> {
    const s = this.requireSelection();
    return (await this.deps.engine.eventActions(s.path, await this.deps.documents.read(s.path), this.targetOf(s.node))).actions;
  }

  private _viewport: ViewportConfig | null = null;

  get viewport(): ViewportConfig | null {
    return this._viewport;
  }

  /** Emulates a device in the running app (null: the real window). */
  async setViewport(config: ViewportConfig | null): Promise<void> {
    await this.deps.runtime.setViewport(config);
    this._viewport = config;
    this.viewportEmitter.fire(config);
    await this.refreshTree();
  }

  removeProperty(name: string, path: string[] = []): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'removeProperty', { target: this.targetOf(s.node), name, path });
  }

  /** Creates (or extracts the closure into) a handler method and opens it. */
  async createEventHandler(event: string): Promise<EditOutcome> {
    const s = this.requireSelection();
    const outcome = await this.applyEdit(s.path, 'createEventHandler', { target: this.targetOf(s.node), name: event });
    if (outcome.status === 'applied') await this.goToHandler(event);
    return outcome;
  }

  /** Opens the method an event points to (method references only). */
  async goToHandler(event: string): Promise<boolean> {
    const s = this._selection;
    const value = s?.description?.events.find((e) => e.name === event)?.value as
      | { kind: string; declaration?: { path: string; line: number; column: number }; offset?: number }
      | undefined;
    if (value?.declaration) {
      await this.deps.ui.openSource(value.declaration);
      return true;
    }
    return false;
  }

  /** Live PNG (base64) of the selected widget as painted by Flutter. */
  async previewSelection(maxSize = 320): Promise<string | undefined> {
    const node = this._selection?.node;
    if (!node) return undefined;
    try {
      const shot = await this.deps.runtime.screenshot({ id: node.id }, maxSize);
      return shot.png ?? undefined;
    } catch (error) {
      this.deps.logger.trace(`screenshot failed: ${describeError(error)}`);
      return undefined;
    }
  }

  deleteSelected(): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'deleteWidget', { target: this.targetOf(s.node) });
  }

  duplicateSelected(): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'duplicateWidget', { target: this.targetOf(s.node) });
  }

  wrapSelected(wrapperId: string): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'wrapWidget', { target: this.targetOf(s.node), wrapper: wrapperId });
  }

  unwrapSelected(): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'unwrapWidget', { target: this.targetOf(s.node) });
  }

  moveSelected(direction: 'up' | 'down'): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'moveSibling', { target: this.targetOf(s.node), direction });
  }

  insertIntoSelected(definitionId: string, slot?: string): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.insertWidget(s.path, { parent: this.targetOf(s.node), slot, widget: { definitionId } });
  }

  /** Design-time data suggestions (flutter_designer.yaml) for a palette entry. */
  private async suggestionsFor(definitionId: string): Promise<Record<string, string>> {
    try {
      const definition = (await this.deps.engine.palette()).widgets.find((w) => w.id === definitionId);
      return Object.fromEntries((definition?.requiredInputs ?? []).filter((i) => i.suggestion).map((i) => [i.name, i.suggestion!]));
    } catch {
      return {};
    }
  }

  /** Converts the selection (Row↔Column, static↔animated, button kinds). */
  convertSelected(to: string): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.applyEdit(s.path, 'convertWidget', { target: this.targetOf(s.node), to });
  }

  /** Copies the selected widget's source and the imports it needs. */
  async copySelected(): Promise<CopiedWidget> {
    const s = this.requireSelection();
    const content = await this.deps.documents.read(s.path);
    this.clipboard = await this.deps.engine.copyWidget(s.path, content, this.targetOf(s.node));
    await this.deps.ui.writeClipboard?.(this.clipboard.source);
    this.deps.logger.info(`Copied ${this.clipboard.className}`);
    return this.clipboard;
  }

  async cutSelected(): Promise<EditOutcome> {
    await this.copySelected();
    return this.deleteSelected();
  }

  get hasClipboard(): boolean {
    return this.clipboard !== undefined;
  }

  /**
   * Pastes the copied widget: as the next sibling when the selection sits in
   * a children list, otherwise into the selection's default slot. Imports
   * the copied widget needs are added to the destination file.
   */
  pasteIntoSelection(): Promise<EditOutcome> {
    const s = this.requireSelection();
    const copied = this.clipboard;
    if (!copied) return Promise.resolve({ status: 'skipped', reason: 'Nothing copied' });
    const parent = s.description?.parent as { line?: number; column?: number; index?: number } | null | undefined;
    const widget = { source: copied.source };
    if (parent?.line !== undefined && parent.index !== undefined) {
      return this.insertWidget(s.path, {
        parent: { line: parent.line, column: parent.column },
        after: this.targetOf(s.node),
        widget,
        imports: copied.imports,
      });
    }
    return this.insertWidget(s.path, { parent: this.targetOf(s.node), widget, imports: copied.imports });
  }

  /** Inserts raw Dart widget source (e.g. `Image.asset('a.png')`) into the selection. */
  insertSourceIntoSelected(source: string, slot?: string): Promise<EditOutcome> {
    const s = this.requireSelection();
    return this.insertWidget(s.path, { parent: this.targetOf(s.node), slot, widget: { source } });
  }

  /** Starts click-to-place in the app for a palette definition. */
  async beginPlacement(definitionId: string, label: string): Promise<void> {
    await this.deps.runtime.beginPlacement(definitionId, label);
  }

  private insertWidget(path: string, params: Record<string, unknown>): Promise<EditOutcome> {
    return this.applyEdit(path, 'insertWidget', params);
  }

  /**
   * Runs one engine edit transaction and applies it. Serialized: edits never
   * interleave. Resolves decisions/inputs with the user and retries.
   */
  applyEdit(path: string, operation: string, params: Record<string, unknown>, opts: EditOptions = {}): Promise<EditOutcome> {
    const run = this.editQueue.then(() => this.runEdit(path, operation, params, opts));
    this.editQueue = run.catch(() => undefined);
    return run;
  }

  private async runEdit(path: string, operation: string, params: Record<string, unknown>, opts: EditOptions): Promise<EditOutcome> {
    const { engine, documents, ui, logger } = this.deps;
    this.busyEmitter.fire(true);
    try {
      let current = { ...params };
      for (let attempt = 0; attempt < 4; attempt++) {
        const before = await documents.read(path);
        let result: EditResult;
        try {
          result = await engine.edit(path, before, operation, current);
        } catch (error) {
          const message = error instanceof RpcError ? error.message : describeError(error);
          if (!opts.quiet) ui.error(`Edit failed: ${message}`);
          return { status: 'failed', reason: message };
        }
        switch (result.status) {
          case 'ok':
            return await this.commit(path, before, result, opts);
          case 'noChange':
            return { status: 'skipped', reason: 'No change' };
          case 'needsDecision': {
            const choice = await ui.pick(result.message, result.options);
            if (!choice) return { status: 'skipped', reason: 'Cancelled' };
            current = { ...current, strategy: choice };
            continue;
          }
          case 'refused': {
            if (result.code === 'requiresInput' && Array.isArray(result.data?.data?.inputs ?? result.data?.inputs)) {
              const inputs: { name: string; type: string; suggestion?: string }[] = result.data?.data?.inputs ?? result.data?.inputs;
              const definitionId: string | undefined = result.data?.data?.definitionId ?? result.data?.definitionId;
              const suggestions = definitionId ? await this.suggestionsFor(definitionId) : {};
              const args: Record<string, string> = { ...((current.arguments as Record<string, string>) ?? {}) };
              for (const input of inputs) {
                const value = await ui.input(
                  `Dart expression for "${input.name}" (${input.type})`,
                  input.type,
                  suggestions[input.name],
                );
                if (!value) return { status: 'skipped', reason: 'Cancelled' };
                args[input.name] = value;
              }
              current = { ...current, arguments: args };
              continue;
            }
            if (!opts.quiet) ui.error(result.message);
            logger.info(`Edit refused (${result.code}): ${result.message}`);
            return { status: 'failed', reason: result.message };
          }
          case 'rejected': {
            const details = result.diagnostics.map((d) => `${d.line}:${d.column} ${d.message}`).join('\n');
            if (!opts.quiet) ui.error(`${result.message}\n${details}`);
            logger.warn(`Edit rejected:\n${details}`);
            return { status: 'failed', reason: result.message };
          }
        }
      }
      return { status: 'failed', reason: 'Too many retries' };
    } finally {
      this.busyEmitter.fire(false);
    }
  }

  private async commit(path: string, before: string, result: Extract<EditResult, { status: 'ok' }>, opts: EditOptions): Promise<EditOutcome> {
    const { documents, history, ui, logger } = this.deps;
    const selectionBefore = this.selectionAnchor();
    if (!(await documents.replace(path, before, result.newContent))) {
      const reason = 'The file changed while the edit was computed; please retry.';
      if (!opts.quiet) ui.error(reason);
      return { status: 'failed', reason };
    }
    await documents.save(path);
    const selectionAfter: AnchorRef | undefined = result.anchor
      ? { path, line: result.anchor.line, column: result.anchor.column, occurrence: this._selection?.node.occurrence ?? 0 }
      : opts.reselect;
    history.push({
      label: result.label,
      path,
      before,
      after: result.newContent,
      selectionBefore,
      selectionAfter,
      coalesceKey: opts.coalesceKey,
      time: Date.now(),
    });
    logger.info(`✔ ${result.label}${result.constRepaired ? ' (const repaired)' : ''}`);
    const reloaded = await this.reloadOrRollback(path, result.newContent, before);
    if (!reloaded) return { status: 'failed', reason: 'Hot reload failed; the edit was rolled back.' };
    this.editEmitter.fire({ label: result.label, path });
    await this.reselect(selectionAfter);
    return { status: 'applied', label: result.label };
  }

  /** Hot reload; on failure restores [previous] so the project never stays broken. */
  private async reloadOrRollback(path: string, applied: string, previous: string): Promise<boolean> {
    try {
      await this.deps.reload.afterSave();
      return true;
    } catch (error) {
      this.deps.logger.error('Hot reload failed after the edit; rolling back', error);
      if (await this.deps.documents.replace(path, applied, previous)) {
        await this.deps.documents.save(path);
        this.deps.history.commitUndo();
        try {
          await this.deps.reload.reloadAndWait();
        } catch {
          // Report below.
        }
      }
      this.deps.ui.error(`Hot reload failed (${describeError(error)}). The edit was rolled back.`);
      return false;
    }
  }

  private async reselect(anchor: AnchorRef | undefined): Promise<void> {
    if (!anchor) {
      await this.refreshSelection();
      return;
    }
    try {
      const node = await this.deps.runtime.select({
        file: pathToFileUri(anchor.path),
        line: anchor.line,
        column: anchor.column,
        occurrence: anchor.occurrence ?? 0,
      });
      // Same element instance as before: no selectionChanged event; refresh.
      if (node && this._selection && node.id === this._selection.node.id) await this.handleSelection(node);
    } catch (error) {
      this.deps.logger.warn(`Could not reselect after edit: ${describeError(error)}`);
    }
  }

  async undo(): Promise<boolean> {
    return this.step('undo');
  }

  async redo(): Promise<boolean> {
    return this.step('redo');
  }

  private step(kind: 'undo' | 'redo'): Promise<boolean> {
    const run = this.editQueue.then(async () => {
      const { history, documents, ui } = this.deps;
      const entry = kind === 'undo' ? history.peekUndo() : history.peekRedo();
      if (!entry) return false;
      const [from, to] = kind === 'undo' ? [entry.after, entry.before] : [entry.before, entry.after];
      if (!(await documents.replace(entry.path, from, to))) {
        history.invalidate(entry.path);
        ui.error(`Cannot ${kind} "${entry.label}": the file was modified outside the designer. Use the editor's undo instead.`);
        return false;
      }
      await documents.save(entry.path);
      if (kind === 'undo') history.commitUndo();
      else history.commitRedo();
      this.deps.logger.info(`${kind === 'undo' ? '↶' : '↷'} ${entry.label}`);
      await this.deps.reload.afterSave();
      this.editEmitter.fire({ label: `${kind} ${entry.label}`, path: entry.path });
      await this.reselect(kind === 'undo' ? entry.selectionBefore : entry.selectionAfter);
      return true;
    });
    this.editQueue = run.catch(() => undefined);
    return run;
  }

  // ---------------------------------------------------------------------------
  // Requests coming from the app (drop, drag-move, keyboard)
  // ---------------------------------------------------------------------------

  private async handleDrop(event: DropRequestedEvent): Promise<void> {
    const { parent, before, after, kind } = event.target;
    if (!parent.location) return this.deps.ui.error('The drop target has no source location.');
    const path = locationToPath(parent.location);
    const sameFile = (n: NodeRef | null) => n?.location && locationToPath(n.location) === path ? this.targetOf(n) : undefined;
    await this.insertWidget(path, {
      parent: this.targetOf(parent),
      before: kind === 'list' && !event.target.position ? sameFile(before) : undefined,
      after: kind === 'list' && !event.target.position ? sameFile(after) : undefined,
      widget: { definitionId: event.token },
      positioned: event.target.position ? { left: event.target.position.x, top: event.target.position.y } : undefined,
    });
  }

  private async handleMove(event: MoveRequestedEvent): Promise<void> {
    const { node, target } = event;
    if (!node.location || !target.parent.location) return;
    const path = locationToPath(node.location);
    if (locationToPath(target.parent.location) !== path) {
      this.deps.ui.error('Moving a widget to a parent declared in another file is not supported yet.');
      return;
    }
    const position = target.position;
    if (position && event.withinStack) {
      const left = Math.round(position.x);
      const top = Math.round(position.y);
      if (node.type === 'Positioned') {
        await this.applyEdit(path, 'setProperties', {
          target: this.targetOf(node),
          values: [
            { name: 'left', value: { kind: 'literal', value: left } },
            { name: 'top', value: { kind: 'literal', value: top } },
          ],
        });
      } else {
        await this.applyEdit(path, 'wrapWidget', {
          target: this.targetOf(node),
          template: `@{Positioned}(left: ${left}, top: ${top}, child: $child)`,
        });
      }
      return;
    }
    const sameFile = (n: NodeRef | null) => n?.location && locationToPath(n.location) === path ? this.targetOf(n) : undefined;
    await this.applyEdit(path, 'moveWidget', {
      target: this.targetOf(node),
      parent: this.targetOf(target.parent),
      before: sameFile(target.before),
      after: sameFile(target.after),
    });
  }

  private async handleAction(event: ActionRequestedEvent): Promise<void> {
    try {
      switch (event.action) {
        case 'delete':
          await this.deleteSelected();
          break;
        case 'duplicate':
          await this.duplicateSelected();
          break;
        case 'undo':
          await this.undo();
          break;
        case 'redo':
          await this.redo();
          break;
        case 'moveUp':
          await this.moveSelected('up');
          break;
        case 'moveDown':
          await this.moveSelected('down');
          break;
        case 'toggleMode':
          await this.toggleMode();
          break;
        case 'openSource':
          await this.openSelectionSource();
          break;
        case 'primaryEdit':
          this.deps.ui.focusProperties();
          break;
        case 'copy':
          await this.copySelected();
          break;
        case 'cut':
          await this.cutSelected();
          break;
        case 'paste':
          await this.pasteIntoSelection();
          break;
      }
    } catch (error) {
      this.deps.ui.error(describeError(error));
    }
  }

  async openSelectionSource(): Promise<void> {
    const node = this._selection?.node;
    if (!node?.location) return;
    await this.deps.ui.openSource({ path: locationToPath(node.location), line: node.location.line, column: node.location.column });
  }

  hotRestart(): Promise<void> {
    return this.deps.reload.restart();
  }

  hotReload(): Promise<void> {
    return this.deps.reload.reloadAndWait();
  }
}
