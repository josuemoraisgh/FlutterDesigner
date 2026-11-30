import { Logger, silentLogger } from '../logger';

/** Error reported by a JSON-RPC peer. `code` is the engine's semantic code. */
export class RpcError extends Error {
  constructor(
    readonly method: string,
    readonly code: string,
    message: string,
    readonly data?: unknown,
  ) {
    super(message);
  }
}

/**
 * JSON-RPC 2.0 client with LSP-style `Content-Length` framing over byte
 * streams. Tolerates noise before a header (e.g. tool banners on stdout).
 */
export class FramedJsonRpcClient {
  private buffer = Buffer.alloc(0);
  private nextId = 1;
  private readonly pending = new Map<number, { method: string; resolve: (v: any) => void; reject: (e: Error) => void }>();
  private closed = false;

  constructor(private readonly write: (data: Buffer) => void, private readonly logger: Logger = silentLogger) {}

  /** Feed bytes received from the peer. */
  receive(chunk: Buffer): void {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    for (;;) {
      const headerStart = this.buffer.indexOf('Content-Length:');
      if (headerStart < 0) {
        if (this.buffer.length > 64) this.buffer = this.buffer.subarray(this.buffer.length - 64);
        return;
      }
      if (headerStart > 0) {
        this.logger.trace(`engine stdout noise: ${this.buffer.subarray(0, headerStart).toString().trim()}`);
        this.buffer = this.buffer.subarray(headerStart);
      }
      const headerEnd = this.buffer.indexOf('\r\n\r\n');
      if (headerEnd < 0) return;
      const match = /Content-Length:\s*(\d+)/i.exec(this.buffer.subarray(0, headerEnd).toString('ascii'));
      if (!match) {
        this.buffer = this.buffer.subarray(headerEnd + 4);
        continue;
      }
      const length = Number(match[1]);
      const bodyStart = headerEnd + 4;
      if (this.buffer.length < bodyStart + length) return;
      const body = this.buffer.subarray(bodyStart, bodyStart + length).toString('utf8');
      this.buffer = this.buffer.subarray(bodyStart + length);
      this.handle(body);
    }
  }

  request<T>(method: string, params: unknown = {}): Promise<T> {
    if (this.closed) return Promise.reject(new RpcError(method, 'closed', 'Code engine is not running'));
    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { method, resolve, reject });
      this.send({ jsonrpc: '2.0', id, method, params });
    });
  }

  notify(method: string, params: unknown = {}): void {
    if (!this.closed) this.send({ jsonrpc: '2.0', method, params });
  }

  /** Rejects pending requests (peer died). */
  close(reason: string): void {
    this.closed = true;
    for (const [, p] of this.pending) p.reject(new RpcError(p.method, 'closed', reason));
    this.pending.clear();
  }

  private send(message: unknown): void {
    const body = Buffer.from(JSON.stringify(message), 'utf8');
    this.write(Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`, 'ascii'), body]));
  }

  private handle(body: string): void {
    let message: any;
    try {
      message = JSON.parse(body);
    } catch {
      this.logger.warn('Malformed engine message');
      return;
    }
    if (typeof message.id !== 'number') return;
    const pending = this.pending.get(message.id);
    if (!pending) return;
    this.pending.delete(message.id);
    if (message.error) {
      const data = message.error.data ?? {};
      pending.reject(new RpcError(pending.method, data.code ?? String(message.error.code), message.error.message, data));
    } else {
      pending.resolve(message.result);
    }
  }
}
