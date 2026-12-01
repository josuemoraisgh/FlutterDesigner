/**
 * The official Flutter tools by composition (ADR 0013): the DevTools pages
 * (Inspector, Property Editor, Editor Sidebar) served by the user's own SDK
 * and embedded in the designer, unmodified. No `vscode` here.
 */
import { ChildProcess, execFile, spawn } from 'child_process';
import * as path from 'path';
import { Disposable } from '../events';
import { Logger } from '../logger';

/** DevTools screens the designer embeds (ids of DevTools 2.61). */
export type DevToolsPage = 'inspector' | 'propertyEditor' | 'editorSidebar';

export interface DevToolsServerInfo {
  host: string;
  port: number;
  protocolVersion?: string;
}

export interface DevToolsPageOptions {
  page: DevToolsPage;
  /** The app's VM service (pages that inspect an app). */
  vmServiceUri?: string;
  dtdUri?: string;
  theme: 'dark' | 'light';
  /** `#rrggbb`: blends the page into the editor. */
  backgroundColor?: string;
  fontSize?: number;
}

/**
 * URL of an embedded DevTools page. `embedMode=one` hides DevTools' own
 * chrome (one screen); `ide=VSCode` enables the editor integrations.
 */
export function devToolsPageUrl(server: DevToolsServerInfo, options: DevToolsPageOptions): string {
  const query = new URLSearchParams();
  query.set('embedMode', 'one');
  query.set('ide', 'VSCode');
  query.set('theme', options.theme);
  if (options.backgroundColor) query.set('backgroundColor', options.backgroundColor);
  if (options.fontSize) query.set('fontSize', String(options.fontSize));
  if (options.vmServiceUri) query.set('uri', options.vmServiceUri);
  if (options.dtdUri) query.set('dtdUri', options.dtdUri);
  return `http://${server.host}:${server.port}/${options.page}?${query.toString()}`;
}

/** First `server.started` event in `dart devtools --machine` output. */
export function parseDevToolsStarted(output: string): DevToolsServerInfo | undefined {
  for (const line of output.split(/\r?\n/)) {
    const text = line.trim();
    if (!text.startsWith('{')) continue;
    try {
      const json = JSON.parse(text) as { event?: string; params?: { host?: string; port?: number; protocolVersion?: string } };
      if (json.event === 'server.started' && json.params?.host && json.params.port) {
        return { host: json.params.host, port: json.params.port, protocolVersion: json.params.protocolVersion };
      }
    } catch {
      // Not JSON: ignore.
    }
  }
  return undefined;
}

export interface DtdInstance {
  wsUri: string;
  workspaceRoot?: string;
  epoch?: number;
  pid?: number;
}

/**
 * The Dart Tooling Daemon to share with DevTools (`dart tooling-daemon
 * --list --machine`): the newest one whose workspace contains
 * [projectRoot] — normally Dart-Code's, which offers editor services
 * (jump to code from the Inspector).
 */
export function chooseDtd(listOutput: string, projectRoot: string): DtdInstance | undefined {
  let list: DtdInstance[];
  try {
    const start = listOutput.indexOf('[');
    list = start < 0 ? [] : (JSON.parse(listOutput.substring(start)) as DtdInstance[]);
  } catch {
    return undefined;
  }
  const norm = (p: string) => path.resolve(p).replace(/\\/g, '/').toLowerCase().replace(/\/$/, '');
  const project = norm(projectRoot);
  const candidates = list.filter((d) => {
    if (!d.wsUri || !d.workspaceRoot) return false;
    const root = norm(d.workspaceRoot.replace(/^file:\/\/\/?/, ''));
    return project === root || project.startsWith(`${root}/`);
  });
  candidates.sort((a, b) => (b.epoch ?? 0) - (a.epoch ?? 0));
  return candidates[0];
}

/**
 * A DevTools server of the user's SDK (`dart devtools --machine`), started
 * on demand and shared by every embedded page of the window.
 */
export class DevToolsServer implements Disposable {
  private process: ChildProcess | undefined;
  private starting: Promise<DevToolsServerInfo> | undefined;

  constructor(
    private readonly dartExecutable: string,
    private readonly logger: Logger,
    private readonly timeoutMs = 30000,
  ) {}

  /** Starts the server once (later calls reuse it). */
  start(dtdUri?: string): Promise<DevToolsServerInfo> {
    this.starting ??= new Promise<DevToolsServerInfo>((resolve, reject) => {
      const args = ['devtools', '--machine', '--port=0', '--no-launch-browser', ...(dtdUri ? [`--dtd-uri=${dtdUri}`] : [])];
      const proc = spawn(this.dartExecutable, args, { shell: needsShell(this.dartExecutable), windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
      this.process = proc;
      let output = '';
      const timer = setTimeout(() => reject(new Error(`DevTools did not start in ${this.timeoutMs / 1000} s: ${output.slice(-300)}`)), this.timeoutMs);
      proc.stdout!.on('data', (chunk: Buffer) => {
        output += chunk.toString();
        const info = parseDevToolsStarted(output);
        if (info) {
          clearTimeout(timer);
          this.logger.info(`DevTools ${info.protocolVersion ?? ''} at http://${info.host}:${info.port}${dtdUri ? ' (with the editor DTD)' : ''}`);
          resolve(info);
        }
      });
      proc.stderr!.on('data', (chunk: Buffer) => (output += chunk.toString()));
      proc.on('exit', (code) => {
        clearTimeout(timer);
        this.process = undefined;
        this.starting = undefined;
        reject(new Error(`DevTools exited (${code}): ${output.slice(-300)}`));
      });
    });
    return this.starting;
  }

  /** Running DTDs of this machine (`dart tooling-daemon --list --machine`). */
  listDtds(): Promise<string> {
    return new Promise((resolve) => {
      execFile(this.dartExecutable, ['tooling-daemon', '--list', '--machine'], { shell: needsShell(this.dartExecutable), windowsHide: true, timeout: 15000 }, (_error, stdout) =>
        resolve(stdout ?? ''),
      );
    });
  }

  dispose(): void {
    const proc = this.process;
    this.process = undefined;
    this.starting = undefined;
    if (!proc?.pid) return;
    proc.stdout?.destroy();
    proc.stderr?.destroy();
    if (process.platform === 'win32') {
      // A `.bat` launcher runs dart in a child process: end the whole tree.
      execFile('taskkill', ['/pid', String(proc.pid), '/T', '/F'], { windowsHide: true }, () => undefined);
    } else {
      proc.kill();
    }
  }
}

/** `dart.bat` (Flutter's launcher on Windows) needs a shell; `dart.exe` does not. */
function needsShell(executable: string): boolean {
  return process.platform === 'win32' && !/\.exe$/i.test(executable);
}
