import * as path from 'path';
import * as vscode from 'vscode';
import { CodeEngine } from '../../core/engine/codeEngine';
import { Logger, describeError } from '../../core/logger';

export interface AssetItem {
  path: string;
  absolute: string;
}

const IMAGE = /\.(png|jpe?g|gif|webp|bmp|svg)$/i;

/** Assets declared in pubspec.yaml (expanded by the engine). */
export class AssetsProvider implements vscode.TreeDataProvider<AssetItem> {
  private readonly changed = new vscode.EventEmitter<AssetItem | undefined>();
  readonly onDidChangeTreeData = this.changed.event;

  constructor(private readonly engine: () => Promise<CodeEngine | undefined>, private readonly logger: Logger) {}

  refresh(): void {
    this.changed.fire(undefined);
  }

  getTreeItem(item: AssetItem): vscode.TreeItem {
    const tree = new vscode.TreeItem(path.basename(item.path));
    tree.description = path.dirname(item.path);
    tree.resourceUri = vscode.Uri.file(item.absolute);
    tree.contextValue = IMAGE.test(item.path) ? 'imageAsset' : 'asset';
    const tooltip = new vscode.MarkdownString(`\`${item.path}\``);
    if (IMAGE.test(item.path)) tooltip.appendMarkdown(`\n\n![preview](${vscode.Uri.file(item.absolute).toString()}|height=96)`);
    tree.tooltip = tooltip;
    tree.command = { command: 'vscode.open', title: 'Open', arguments: [vscode.Uri.file(item.absolute)] };
    return tree;
  }

  async getChildren(): Promise<AssetItem[]> {
    try {
      const engine = await this.engine();
      if (!engine) return [];
      const info = await engine.projectInfo();
      return (info.assets as string[]).map((asset) => ({ path: asset, absolute: path.join(info.root as string, asset) }));
    } catch (error) {
      this.logger.warn(`Assets: ${describeError(error)}`);
      return [];
    }
  }
}
