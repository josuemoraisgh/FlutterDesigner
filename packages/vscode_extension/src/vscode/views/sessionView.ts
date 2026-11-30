import * as vscode from 'vscode';
import { DesignerMode } from '../../core/runtime/protocol';
import { DesignSession } from '../../core/session/designSession';
import { ConnectionState } from '../sessionManager';

interface Row {
  label: string;
  description?: string;
  icon: string;
  command?: vscode.Command;
}

/** Session status rows + RUN | DESIGN status bar toggle. */
export class SessionStatus implements vscode.TreeDataProvider<Row>, vscode.Disposable {
  private readonly changed = new vscode.EventEmitter<Row | undefined>();
  readonly onDidChangeTreeData = this.changed.event;
  private readonly statusItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 100);
  private readonly viewportItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 99);
  private state: ConnectionState = { kind: 'idle' };
  private session: DesignSession | undefined;
  private busy = false;
  private sessionDisposables: { dispose(): void }[] = [];

  constructor() {
    this.statusItem.command = 'flutterDesigner.toggleMode';
  }

  setState(state: ConnectionState): void {
    this.state = state;
    this.render();
  }

  setSession(session: DesignSession | undefined): void {
    for (const d of this.sessionDisposables) d.dispose();
    this.sessionDisposables = [];
    this.session = session;
    if (session) {
      this.sessionDisposables.push(
        session.onDidChangeMode(() => this.render()),
        session.onBusy((b) => {
          this.busy = b;
          this.render();
        }),
        session.history.onDidChange(() => this.updateHistoryContext()),
        session.onDidChangeViewport(() => this.render()),
      );
    }
    this.updateHistoryContext();
    this.render();
  }

  private updateHistoryContext(): void {
    void vscode.commands.executeCommand('setContext', 'flutterDesigner.canUndo', !!this.session?.history.canUndo);
    void vscode.commands.executeCommand('setContext', 'flutterDesigner.canRedo', !!this.session?.history.canRedo);
  }

  private render(): void {
    const mode: DesignerMode | undefined = this.session?.mode;
    void vscode.commands.executeCommand('setContext', 'flutterDesigner.designMode', mode === 'design');
    if (this.state.kind === 'connected' && mode) {
      this.statusItem.text = `${this.busy ? '$(sync~spin)' : mode === 'design' ? '$(edit)' : '$(play)'} ${mode === 'design' ? 'DESIGN' : 'RUN'}`;
      this.statusItem.tooltip = `Flutter Designer: ${mode.toUpperCase()} mode — click to switch (Ctrl+Alt+D)`;
      this.statusItem.backgroundColor = mode === 'design' ? new vscode.ThemeColor('statusBarItem.warningBackground') : undefined;
      this.statusItem.show();
      const v = this.session?.viewport;
      this.viewportItem.text = `$(device-mobile) ${v?.width ? `${v.width}×${v.height}` : 'Window'}${v?.brightness === 'dark' ? ' ☾' : ''}${v?.textScale && v.textScale !== 1 ? ` A×${v.textScale}` : ''}`;
      this.viewportItem.tooltip = 'Flutter Designer: emulated viewport (size, rotation, text scale, brightness)';
      this.viewportItem.command = 'flutterDesigner.viewport';
      if (this.session?.runtime.capabilities.has('viewport')) this.viewportItem.show();
      else this.viewportItem.hide();
    } else {
      this.statusItem.hide();
      this.viewportItem.hide();
    }
    this.changed.fire(undefined);
  }

  getTreeItem(row: Row): vscode.TreeItem {
    const item = new vscode.TreeItem(row.label);
    item.description = row.description;
    item.iconPath = new vscode.ThemeIcon(row.icon);
    item.command = row.command;
    return item;
  }

  getChildren(): Row[] {
    const s = this.state;
    if (s.kind === 'idle') return [];
    const rows: Row[] = [
      {
        label: s.kind === 'connected' ? 'Connected' : s.kind === 'connecting' ? 'Connecting' : s.kind === 'noRuntime' ? 'Designer runtime not found' : 'Error',
        description: s.detail,
        icon: s.kind === 'connected' ? 'pass-filled' : s.kind === 'connecting' ? 'loading~spin' : 'warning',
        command: s.kind === 'noRuntime' ? { command: 'flutterDesigner.startDesignSession', title: 'Start Design Session' } : undefined,
      },
    ];
    if (s.kind === 'connected' && this.session) {
      const design = this.session.mode === 'design';
      rows.push(
        { label: design ? 'DESIGN mode' : 'RUN mode', description: 'click to switch', icon: design ? 'edit' : 'play', command: { command: 'flutterDesigner.toggleMode', title: 'Toggle' } },
        { label: 'Hot Reload', icon: 'refresh', command: { command: 'flutterDesigner.hotReload', title: 'Hot Reload' } },
        { label: 'Hot Restart', icon: 'debug-restart', command: { command: 'flutterDesigner.hotRestart', title: 'Hot Restart' } },
        { label: 'Designer Log', icon: 'output', command: { command: 'flutterDesigner.showLog', title: 'Log' } },
      );
      if (this.session.runtime.kind === 'inspector') {
        rows.splice(1, 0, {
          label: 'Basic mode',
          description: 'select & edit only — click for the full designer',
          icon: 'info',
          command: { command: 'flutterDesigner.startDesignSession', title: 'Start Design Session' },
        });
      }
    }
    return rows;
  }

  dispose(): void {
    this.statusItem.dispose();
    this.viewportItem.dispose();
    for (const d of this.sessionDisposables) d.dispose();
  }
}
