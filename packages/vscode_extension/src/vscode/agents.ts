import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';
import { selectionContextMarkdown } from '../core/agents/selectionContext';
import { resolveAgentServerLaunch } from '../core/engine/codeEngine';
import { Logger, describeError } from '../core/logger';
import { locationToPath } from '../core/session/designSession';
import { findProjectRoot, resolveToolchain } from './environment';
import { SessionManager } from './sessionManager';

/**
 * AI-agent support: the engine's MCP server registered with VS Code (agent
 * mode sees the designer tools), config files for other agents (Claude Code,
 * Cursor), and "copy selection for AI". Agents produce with the same
 * validated operations the visual designer uses; the user refines visually.
 */
export function registerAgentSupport(context: vscode.ExtensionContext, sessions: SessionManager, logger: Logger): vscode.Disposable[] {
  const disposables: vscode.Disposable[] = [];
  const launchFor = (projectRoot: string) => {
    const toolchain = resolveToolchain();
    return resolveAgentServerLaunch(
      {
        configured: vscode.workspace.getConfiguration('flutterDesigner').get<string>('engine.path') || undefined,
        extensionPath: context.extensionPath,
        dartExecutable: toolchain.dartExecutable,
        dartSdk: toolchain.dartSdk,
      },
      projectRoot,
    );
  };
  const projects = () =>
    (vscode.workspace.workspaceFolders ?? []).map((f) => f.uri.fsPath).filter((root) => fs.existsSync(path.join(root, 'pubspec.yaml')));

  // VS Code ≥ 1.101: agents in VS Code discover the server without any config file.
  const lm = vscode.lm as unknown as { registerMcpServerDefinitionProvider?: typeof vscode.lm.registerMcpServerDefinitionProvider };
  if (typeof lm.registerMcpServerDefinitionProvider === 'function' && typeof vscode.McpStdioServerDefinition === 'function') {
    const changed = new vscode.EventEmitter<void>();
    disposables.push(
      changed,
      vscode.workspace.onDidChangeWorkspaceFolders(() => changed.fire()),
      lm.registerMcpServerDefinitionProvider('flutterDesigner.mcp', {
        onDidChangeMcpServerDefinitions: changed.event,
        provideMcpServerDefinitions: () =>
          projects().flatMap((root) => {
            try {
              const launch = launchFor(root);
              return [new vscode.McpStdioServerDefinition(`Flutter Designer (${path.basename(root)})`, launch.command, launch.args)];
            } catch (error) {
              logger.warn(`MCP server unavailable for ${root}: ${describeError(error)}`);
              return [];
            }
          }),
      }),
    );
  }

  disposables.push(
    vscode.commands.registerCommand('flutterDesigner.configureAgents', safe(logger, async () => {
      const root = findProjectRoot(vscode.window.activeTextEditor?.document.uri);
      if (!root) throw new Error('Open a Flutter project first.');
      const picks = await vscode.window.showQuickPick(
        [
          { label: 'Claude Code', description: '.mcp.json', file: '.mcp.json', key: 'mcpServers', picked: true },
          { label: 'Cursor', description: '.cursor/mcp.json', file: path.join('.cursor', 'mcp.json'), key: 'mcpServers' },
          { label: 'VS Code (other extensions / older VS Code)', description: '.vscode/mcp.json', file: path.join('.vscode', 'mcp.json'), key: 'servers' },
        ],
        { canPickMany: true, title: 'Give AI agents the Flutter Designer tools (MCP)' },
      );
      if (!picks?.length) return;
      const launch = launchFor(root);
      const written: string[] = [];
      for (const pick of picks) {
        const file = path.join(root, pick.file);
        const config = readJson(file);
        const servers = (config[pick.key] ?? {}) as Record<string, unknown>;
        servers['flutter-designer'] = pick.key === 'servers' ? { type: 'stdio', ...launch } : launch;
        config[pick.key] = servers;
        fs.mkdirSync(path.dirname(file), { recursive: true });
        fs.writeFileSync(file, JSON.stringify(config, null, 2) + '\n');
        written.push(pick.file);
      }
      void vscode.window.showInformationMessage(
        `Flutter Designer MCP server configured in ${written.join(', ')} (absolute paths of this machine; run this command again after updating the extension).`,
      );
    })),
    vscode.commands.registerCommand('flutterDesigner.copySelectionForAgent', safe(logger, async () => {
      const session = sessions.session;
      const s = session?.selection;
      if (!session || !s?.node.location) throw new Error('Select a widget in the app or the Widget Tree first.');
      const document = await vscode.workspace.openTextDocument(vscode.Uri.file(s.path));
      const d = s.description;
      const source = d ? document.getText(new vscode.Range(document.positionAt(d.node.offset), document.positionAt(d.node.end))) : undefined;
      const relative = (file: string) => path.relative(session.projectRoot, file).replace(/\\/g, '/');
      const markdown = selectionContextMarkdown({
        relativePath: relative(s.path),
        line: s.node.location.line,
        column: s.node.location.column,
        widget: s.node.type,
        ancestors: (s.node.ancestors ?? []).slice(0, 5).map((a) => a.type).reverse(),
        description: d,
        source: source && source.split('\n').length <= 60 ? dedent(source) : undefined,
        additional: s.additional
          .filter((n) => n.location)
          .map((n) => ({ relativePath: relative(locationToPath(n.location!)), line: n.location!.line, widget: n.type })),
      });
      await vscode.env.clipboard.writeText(markdown);
      void vscode.window.setStatusBarMessage('Flutter Designer: selection copied for the AI chat', 3000);
    })),
  );
  return disposables;
}

/** Command handler that reports failures instead of rejecting silently. */
function safe(logger: Logger, action: () => Promise<void>): () => Promise<void> {
  return async () => {
    try {
      await action();
    } catch (error) {
      logger.warn(describeError(error));
      void vscode.window.showErrorMessage(describeError(error));
    }
  };
}

function readJson(file: string): Record<string, unknown> {
  if (!fs.existsSync(file)) return {};
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8')) as Record<string, unknown>;
  } catch {
    throw new Error(`${file} is not plain JSON (comments?); add the server manually.`);
  }
}

/** Removes the common indentation of the continuation lines of a source excerpt. */
function dedent(source: string): string {
  const lines = source.split('\n');
  const indents = lines.slice(1).filter((l) => l.trim()).map((l) => l.length - l.trimStart().length);
  const cut = indents.length ? Math.min(...indents) : 0;
  const base = Math.max(0, cut - 2);
  return [lines[0], ...lines.slice(1).map((l) => l.substring(Math.min(base, l.length - l.trimStart().length)))].join('\n');
}
