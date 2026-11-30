import { ChildProcess, spawn } from 'node:child_process';
import * as readline from 'node:readline';

/** Minimal MCP stdio client (what an agent host does), for tests. */
export class McpClient {
  private nextId = 0;
  private readonly pending = new Map<number, { resolve: (v: any) => void; reject: (e: Error) => void }>();
  readonly stderr: string[] = [];

  private constructor(private readonly child: ChildProcess) {
    readline.createInterface({ input: child.stdout! }).on('line', (line) => {
      if (!line.trim()) return;
      const message = JSON.parse(line);
      const waiter = this.pending.get(message.id);
      if (!waiter) return;
      this.pending.delete(message.id);
      if (message.error) waiter.reject(new Error(`${message.error.code}: ${message.error.message}`));
      else waiter.resolve(message.result);
    });
    child.stderr!.on('data', (c: Buffer) => this.stderr.push(c.toString()));
    const fail = (reason: string) => {
      for (const w of this.pending.values()) w.reject(new Error(reason));
      this.pending.clear();
    };
    child.on('exit', (code) => fail(`MCP server exited (${code}): ${this.stderr.join('')}`));
    // Without this listener a spawn failure would crash the test before cleanup.
    child.on('error', (error) => fail(`MCP server failed to start: ${error.message}`));
  }

  static async start(command: string, args: string[]): Promise<McpClient> {
    // `dart` on PATH is a .bat on Windows: run it through the shell (like the engine daemon).
    const shell = process.platform === 'win32' && !command.toLowerCase().endsWith('.exe');
    const client = new McpClient(spawn(command, args, { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true, shell }));
    await client.request('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'e2e', version: '1' } });
    client.child.stdin!.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');
    return client;
  }

  request(method: string, params: Record<string, unknown> = {}): Promise<any> {
    const id = ++this.nextId;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.child.stdin!.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    });
  }

  /** `tools/call`; returns the MCP result ({content, structuredContent, isError}). */
  call(name: string, args: Record<string, unknown> = {}): Promise<{ content: any[]; structuredContent?: any; isError: boolean }> {
    return this.request('tools/call', { name, arguments: args });
  }

  stop(): void {
    this.child.stdin!.end();
    this.child.kill();
  }
}
