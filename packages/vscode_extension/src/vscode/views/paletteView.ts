import * as vscode from 'vscode';
import { CodeEngine, Palette, WidgetDefinitionInfo } from '../../core/engine/codeEngine';
import { Logger, describeError } from '../../core/logger';

export const PALETTE_MIME = 'application/vnd.code.tree.flutterdesigner.palette';

type PaletteNode =
  | { kind: 'group'; name: string }
  | { kind: 'category'; group: string; name: string }
  | { kind: 'package'; name: string; discovered: boolean; version?: string }
  | { kind: 'widget'; definition: WidgetDefinitionInfo }
  | { kind: 'message'; text: string };

/**
 * Widget palette (Flutter SDK / Project / Packages), fed by the engine's
 * registry. Items are draggable onto the Widget Tree; the inline "target"
 * action starts click-to-place in the running app.
 */
export class PaletteProvider implements vscode.TreeDataProvider<PaletteNode>, vscode.TreeDragAndDropController<PaletteNode> {
  readonly dragMimeTypes = [PALETTE_MIME];
  readonly dropMimeTypes: string[] = [];
  private readonly changed = new vscode.EventEmitter<PaletteNode | undefined>();
  readonly onDidChangeTreeData = this.changed.event;
  private palette: Palette | undefined;
  private readonly discovered = new Map<string, WidgetDefinitionInfo[]>();
  private error: string | undefined;

  constructor(
    private readonly engine: () => Promise<CodeEngine | undefined>,
    private readonly logger: Logger,
    /** Real rendering of a palette entry by the running app (base64 PNG). */
    private readonly preview: (definitionId: string) => Promise<string | undefined> = async () => undefined,
  ) {}

  /** Adds the live preview to the tooltip when the item is hovered. */
  async resolveTreeItem(item: vscode.TreeItem, node: PaletteNode): Promise<vscode.TreeItem> {
    if (node.kind !== 'widget') return item;
    try {
      const png = await this.preview(node.definition.id);
      if (png && item.tooltip instanceof vscode.MarkdownString) {
        item.tooltip.appendMarkdown(`\n\n![${node.definition.displayName} preview](data:image/png;base64,${png})`);
      }
    } catch (error) {
      this.logger.trace(`preview ${node.definition.id}: ${describeError(error)}`);
    }
    return item;
  }

  async refresh(): Promise<void> {
    try {
      const engine = await this.engine();
      this.palette = engine ? await engine.palette() : undefined;
      this.error = engine ? undefined : 'Open a Flutter project to see its widgets.';
    } catch (error) {
      this.error = describeError(error);
      this.logger.error('Palette load failed', error);
    }
    this.changed.fire(undefined);
  }

  async discover(name: string): Promise<void> {
    const engine = await this.engine();
    if (!engine) return;
    await vscode.window.withProgress({ location: { viewId: 'flutterDesigner.palette' }, title: `Analyzing ${name}…` }, async () => {
      this.discovered.set(name, await engine.discoverPackage(name));
    });
    this.changed.fire(undefined);
  }

  getTreeItem(node: PaletteNode): vscode.TreeItem {
    switch (node.kind) {
      case 'group': {
        const item = new vscode.TreeItem(node.name, vscode.TreeItemCollapsibleState.Expanded);
        item.iconPath = new vscode.ThemeIcon(node.name === 'Project' ? 'folder-library' : node.name === 'Packages' ? 'package' : 'symbol-namespace');
        return item;
      }
      case 'category':
        return new vscode.TreeItem(node.name, vscode.TreeItemCollapsibleState.Collapsed);
      case 'package': {
        const item = new vscode.TreeItem(node.name, vscode.TreeItemCollapsibleState.Collapsed);
        item.description = node.version;
        item.contextValue = 'palettePackage';
        item.iconPath = new vscode.ThemeIcon('package');
        item.tooltip = node.discovered || this.discovered.has(node.name) ? undefined : 'Expand to discover designable widgets with the analyzer';
        return item;
      }
      case 'widget': {
        const d = node.definition;
        const item = new vscode.TreeItem(d.displayName, vscode.TreeItemCollapsibleState.None);
        item.iconPath = new vscode.ThemeIcon(d.icon ?? 'symbol-class');
        item.contextValue = 'paletteWidget';
        item.description = d.requiredInputs.length ? `needs ${d.requiredInputs.map((i) => i.name).join(', ')}` : undefined;
        const tooltip = new vscode.MarkdownString(`**${d.displayName}**  \n\`${d.importId}\``);
        if (d.description) tooltip.appendMarkdown(`\n\n${d.description}`);
        tooltip.appendMarkdown('\n\nDrag onto the Widget Tree, or use ◎ to place it in the running app.');
        item.tooltip = tooltip;
        item.command = { command: 'flutterDesigner.placeWidget', title: 'Place in App', arguments: [node] };
        return item;
      }
      case 'message':
        return new vscode.TreeItem(node.text);
    }
  }

  async getChildren(node?: PaletteNode): Promise<PaletteNode[]> {
    if (!this.palette) {
      if (!node && !this.error) await this.refresh();
      if (!this.palette) return node ? [] : [{ kind: 'message', text: this.error ?? 'Loading…' }];
    }
    const widgets = this.palette.widgets;
    if (!node) {
      return ['Flutter SDK', 'Project', 'Packages'].map((name) => ({ kind: 'group' as const, name }));
    }
    if (node.kind === 'group') {
      if (node.name === 'Packages') {
        return this.palette.packages.map((p) => ({ kind: 'package' as const, name: p.name, discovered: p.discovered, version: p.version }));
      }
      const categories = [...new Set(widgets.filter((w) => w.group === node.name).map((w) => w.category))];
      if (categories.length === 0) return [{ kind: 'message', text: node.name === 'Project' ? 'No widgets in lib/ yet' : 'Empty' }];
      return categories.map((name) => ({ kind: 'category' as const, group: node.name, name }));
    }
    if (node.kind === 'category') {
      return widgets
        .filter((w) => w.group === node.group && w.category === node.name)
        .map((definition) => ({ kind: 'widget' as const, definition }));
    }
    if (node.kind === 'package') {
      const declared = widgets.filter((w) => w.package === node.name);
      if (!this.discovered.has(node.name)) await this.discover(node.name);
      const found = this.discovered.get(node.name) ?? [];
      const all = [...declared, ...found.filter((f) => !declared.some((d) => d.id === f.id))];
      return all.length ? all.map((definition) => ({ kind: 'widget' as const, definition })) : [{ kind: 'message', text: 'No designable widgets found' }];
    }
    return [];
  }

  handleDrag(source: readonly PaletteNode[], data: vscode.DataTransfer): void {
    const widget = source.find((s): s is Extract<PaletteNode, { kind: 'widget' }> => s.kind === 'widget');
    if (widget) data.set(PALETTE_MIME, new vscode.DataTransferItem(JSON.stringify(widget.definition)));
  }
}

export function definitionOf(node: unknown): WidgetDefinitionInfo | undefined {
  return (node as { kind?: string; definition?: WidgetDefinitionInfo })?.kind === 'widget'
    ? (node as { definition: WidgetDefinitionInfo }).definition
    : undefined;
}
