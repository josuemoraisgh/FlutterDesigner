import * as path from 'path';
import * as vscode from 'vscode';
import { Emitter, Event } from '../core/events';
import { Logger, describeError } from '../core/logger';
import { HotReloader, ReloadCoordinator } from '../core/reload/hotReload';
import { SourceRuntime } from '../core/runtime/sourceRuntime';
import { DesignSession } from '../core/session/designSession';
import { UserInteraction } from '../core/session/ports';
import { VsCodeDocumentStore } from './adapters';
import { findProjectRoot } from './environment';
import { SessionManager } from './sessionManager';

/** Nothing to reload: there is no app. */
const noReload: HotReloader = { reload: async () => undefined, restart: async () => undefined };

/**
 * Properties that follow the cursor (official tools plan, phase 6): while
 * no app is connected, the widget constructor around the editor cursor is
 * selected and the designer's properties panel (and widget tree) work on
 * the code — typed editors, events, binding, undo — through a
 * [DesignSession] on a [SourceRuntime]. A connected app takes over.
 */
export class SourceSessionController implements vscode.Disposable {
  private readonly disposables: vscode.Disposable[] = [];
  private current: { root: string; session: DesignSession; runtime: SourceRuntime } | undefined;
  private timer: NodeJS.Timeout | undefined;
  private readonly sessionEmitter = new Emitter<DesignSession | undefined>();
  /** The code-only session started or ended. */
  readonly onDidChangeSession: Event<DesignSession | undefined> = this.sessionEmitter.event;

  constructor(
    private readonly sessions: SessionManager,
    private readonly ui: UserInteraction,
    private readonly logger: Logger,
  ) {
    this.disposables.push(
      vscode.window.onDidChangeTextEditorSelection((e) => this.schedule(e.textEditor)),
      vscode.window.onDidChangeActiveTextEditor((editor) => editor && this.schedule(editor)),
    );
    sessions.onDidChangeSession((app) => {
      if (app) this.stop();
      else if (vscode.window.activeTextEditor) this.schedule(vscode.window.activeTextEditor);
    });
  }

  get session(): DesignSession | undefined {
    return this.current?.session;
  }

  private schedule(editor: vscode.TextEditor): void {
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.follow(editor), 250);
  }

  private async follow(editor: vscode.TextEditor): Promise<void> {
    if (!vscode.workspace.getConfiguration('flutterDesigner').get<boolean>('propertiesFollowCursor', true)) return this.stop();
    if (this.sessions.session) return; // The running app is the design surface.
    const document = editor.document;
    if (document.languageId !== 'dart' || document.uri.scheme !== 'file') return;
    const root = findProjectRoot(document.uri);
    if (!root || path.relative(path.join(root, 'lib'), document.uri.fsPath).startsWith('..')) return;
    try {
      const current = await this.ensure(root);
      await current.runtime.selectAtCursor(document.uri.fsPath, document.offsetAt(editor.selection.active));
    } catch (error) {
      this.logger.warn(`Properties from code unavailable: ${describeError(error)}`);
    }
  }

  private async ensure(root: string): Promise<{ root: string; session: DesignSession; runtime: SourceRuntime }> {
    if (this.current?.root === root) return this.current;
    this.stop();
    const engine = await this.sessions.engineFor(root);
    const runtime = new SourceRuntime(engine, new VsCodeDocumentStore());
    const session = new DesignSession({
      runtime,
      engine,
      documents: new VsCodeDocumentStore(),
      reload: new ReloadCoordinator(noReload, runtime.onReassembled, this.logger, () => 0, 30000, () => false),
      history: this.sessions.history,
      ui: this.ui,
      logger: this.logger,
      projectRoot: root,
    });
    await session.start();
    this.current = { root, session, runtime };
    this.sessionEmitter.fire(session);
    return this.current;
  }

  private stop(): void {
    const current = this.current;
    if (!current) return;
    this.current = undefined;
    current.session.dispose();
    current.runtime.dispose();
    this.sessionEmitter.fire(undefined);
  }

  dispose(): void {
    if (this.timer) clearTimeout(this.timer);
    this.stop();
    for (const d of this.disposables) d.dispose();
    this.sessionEmitter.dispose();
  }
}
