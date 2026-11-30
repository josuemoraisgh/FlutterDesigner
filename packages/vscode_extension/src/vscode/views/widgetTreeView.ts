import * as path from 'path';
import * as vscode from 'vscode';
import { WidgetDefinitionInfo } from '../../core/engine/codeEngine';
import { Logger, describeError } from '../../core/logger';
import { TreeNode } from '../../core/runtime/protocol';
import { DesignSession, locationToPath } from '../../core/session/designSession';
import { PALETTE_MIME } from './paletteView';

/**
 * Widget Tree: the *runtime* design tree (project widgets actually on
 * screen), synchronized both ways with the selection in the app.
 * Accepts palette drops (insert into the dropped-on widget).
 */
export class WidgetTreeProvider implements vscode.TreeDataProvider<TreeNode>, vscode.TreeDragAndDropController<TreeNode> {
  readonly dragMimeTypes: string[] = [];
  readonly dropMimeTypes = [PALETTE_MIME];
  private readonly changed = new vscode.EventEmitter<TreeNode | undefined>();
  readonly onDidChangeTreeData = this.changed.event;
  private parents = new Map<string, TreeNode>();
  private byId = new Map<string, TreeNode>();
  private session: DesignSession | undefined;
  private view: vscode.TreeView<TreeNode> | undefined;
  private revealing = false;
  private sessionDisposables: { dispose(): void }[] = [];

  constructor(private readonly logger: Logger) {}

  attachView(view: vscode.TreeView<TreeNode>): vscode.Disposable {
    this.view = view;
    return view.onDidChangeSelection(async (e) => {
      if (this.revealing || !this.session) return;
      const [primary, ...others] = e.selection;
      if (!primary) return;
      try {
        await this.session.select({ id: primary.id });
        // Multi-select in the tree mirrors Shift+click in the app.
        for (const other of others) await this.session.toggleInSelection({ id: other.id });
      } catch (err) {
        this.logger.warn(describeError(err));
      }
    });
  }

  setSession(session: DesignSession | undefined): void {
    for (const d of this.sessionDisposables) d.dispose();
    this.sessionDisposables = [];
    this.session = session;
    if (session) {
      this.sessionDisposables.push(
        session.onDidChangeTree(() => this.rebuild()),
        session.onDidChangeSelection((s) => void this.reveal(s?.node.id)),
      );
    }
    this.rebuild();
  }

  private rebuild(): void {
    this.parents = new Map();
    this.byId = new Map();
    const index = (nodes: TreeNode[], parent?: TreeNode) => {
      for (const n of nodes) {
        this.byId.set(n.id, n);
        if (parent) this.parents.set(n.id, parent);
        index(n.children, n);
      }
    };
    index(this.session?.tree?.roots ?? []);
    this.changed.fire(undefined);
    const selected = this.session?.selection?.node.id;
    if (selected) setTimeout(() => void this.reveal(selected), 50);
  }

  private async reveal(id: string | undefined): Promise<void> {
    const node = id ? this.byId.get(id) : undefined;
    if (!node || !this.view?.visible) return;
    this.revealing = true;
    try {
      await this.view.reveal(node, { select: true, focus: false, expand: true });
    } catch {
      // Tree not yet rendered.
    } finally {
      this.revealing = false;
    }
  }

  getTreeItem(node: TreeNode): vscode.TreeItem {
    const item = new vscode.TreeItem(node.type, node.children.length ? vscode.TreeItemCollapsibleState.Expanded : vscode.TreeItemCollapsibleState.None);
    item.id = node.id;
    const where = node.location ? `${path.basename(locationToPath(node.location))}:${node.location.line}` : '';
    item.description = [node.label, node.occurrence > 0 ? `#${node.occurrence + 1}` : undefined].filter(Boolean).join(' ');
    item.tooltip = new vscode.MarkdownString(
      `**${node.type}** ${node.label ?? ''}  \n${where}${node.occurrence > 0 ? `  \nGenerated instance #${node.occurrence + 1} (template edits apply to all)` : ''}`,
    );
    item.contextValue = 'designNode';
    item.iconPath = new vscode.ThemeIcon(node.occurrence > 0 ? 'symbol-array' : node.children.length ? 'symbol-structure' : 'symbol-field');
    return item;
  }

  getChildren(node?: TreeNode): TreeNode[] {
    if (!this.session) return [];
    return node ? node.children : this.session.tree?.roots ?? [];
  }

  getParent(node: TreeNode): TreeNode | undefined {
    return this.parents.get(node.id);
  }

  async handleDrop(target: TreeNode | undefined, data: vscode.DataTransfer): Promise<void> {
    const item = data.get(PALETTE_MIME);
    if (!item || !target?.location || !this.session) return;
    const definition = JSON.parse(await item.asString()) as WidgetDefinitionInfo;
    await this.session.applyEdit(locationToPath(target.location), 'insertWidget', {
      parent: { line: target.location.line, column: target.location.column },
      widget: { definitionId: definition.id },
    });
  }
}
