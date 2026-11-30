import WebSocket from 'ws';
import { Disposable, Emitter, Event } from '../events';
import { Logger, silentLogger } from '../logger';

/** Error returned by the VM service (JSON-RPC error object). */
export class VmServiceError extends Error {
  constructor(
    readonly method: string,
    readonly code: number,
    message: string,
    readonly data?: unknown,
  ) {
    super(`${method} failed (${code}): ${message}`);
  }
}

export interface VmEvent {
  kind: string;
  isolate?: { id: string; name?: string };
  extensionKind?: string;
  extensionData?: Record<string, unknown>;
  extensionRPC?: string;
  service?: string;
  method?: string;
  alias?: string;
  [key: string]: unknown;
}

/** Abstraction of the VM service consumed by higher layers (DIP). */
export interface VmService {
  call<T = Record<string, unknown>>(method: string, params?: Record<string, unknown>): Promise<T>;
  streamListen(streamId: string): Promise<void>;
  onEvent(streamId: string): Event<VmEvent>;
  readonly onClose: Event<void>;
  readonly isOpen: boolean;
  dispose(): void;
}

/**
 * JSON-RPC 2.0 client for the Dart VM Service (through DDS) over WebSocket.
 * The URI carries the VM service's secret auth code; the socket is loopback.
 */
export class VmServiceClient implements VmService {
  private nextId = 1;
  private readonly pending = new Map<string, { method: string; resolve: (v: any) => void; reject: (e: Error) => void }>();
  private readonly streams = new Map<string, Emitter<VmEvent>>();
  private readonly listening = new Set<string>();
  private readonly closeEmitter = new Emitter<void>();
  readonly onClose = this.closeEmitter.event;

  private constructor(private readonly socket: WebSocket, private readonly logger: Logger) {
    socket.on('message', (data) => this.handle(data.toString()));
    socket.on('close', () => this.handleClose());
    socket.on('error', (error) => this.logger.warn(`VM service socket error: ${error.message}`));
  }

  /** Accepts `ws://…/ws`, `http://…/` (converted) or `ws://…/` URIs. */
  static async connect(uri: string, logger: Logger = silentLogger, timeoutMs = 15000): Promise<VmServiceClient> {
    const wsUri = VmServiceClient.toWebSocketUri(uri);
    const socket = new WebSocket(wsUri, { maxPayload: 512 * 1024 * 1024 });
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(`Timed out connecting to ${wsUri}`)), timeoutMs);
      socket.once('open', () => {
        clearTimeout(timer);
        resolve();
      });
      socket.once('error', (error) => {
        clearTimeout(timer);
        reject(error);
      });
    });
    logger.info(`Connected to VM service ${wsUri.replace(/\/[^/]+=\/ws$/, '/…/ws')}`);
    return new VmServiceClient(socket, logger);
  }

  static toWebSocketUri(uri: string): string {
    let result = uri.trim();
    if (result.startsWith('http://')) result = 'ws://' + result.substring('http://'.length);
    if (result.startsWith('https://')) result = 'wss://' + result.substring('https://'.length);
    if (!result.endsWith('/ws')) result = result.endsWith('/') ? `${result}ws` : `${result}/ws`;
    return result;
  }

  get isOpen(): boolean {
    return this.socket.readyState === WebSocket.OPEN;
  }

  call<T = Record<string, unknown>>(method: string, params: Record<string, unknown> = {}): Promise<T> {
    if (!this.isOpen) return Promise.reject(new Error(`VM service is closed (calling ${method})`));
    const id = String(this.nextId++);
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { method, resolve, reject });
      this.socket.send(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
    });
  }

  async streamListen(streamId: string): Promise<void> {
    if (this.listening.has(streamId)) return;
    this.listening.add(streamId);
    try {
      await this.call('streamListen', { streamId });
    } catch (error) {
      // 103 = stream already subscribed: fine.
      if (!(error instanceof VmServiceError && error.code === 103)) {
        this.listening.delete(streamId);
        throw error;
      }
    }
  }

  onEvent(streamId: string): Event<VmEvent> {
    let emitter = this.streams.get(streamId);
    if (!emitter) {
      emitter = new Emitter<VmEvent>();
      this.streams.set(streamId, emitter);
    }
    return emitter.event;
  }

  dispose(): void {
    try {
      this.socket.close();
    } catch {
      // Already closed.
    }
  }

  private handle(text: string): void {
    let message: any;
    try {
      message = JSON.parse(text);
    } catch {
      this.logger.warn('Malformed VM service message');
      return;
    }
    if (message.id !== undefined && (message.result !== undefined || message.error !== undefined)) {
      const pending = this.pending.get(String(message.id));
      if (!pending) return;
      this.pending.delete(String(message.id));
      if (message.error) {
        pending.reject(new VmServiceError(pending.method, message.error.code, message.error.message, message.error.data));
      } else {
        pending.resolve(message.result);
      }
      return;
    }
    if (message.method === 'streamNotify') {
      const streamId: string = message.params?.streamId;
      this.streams.get(streamId)?.fire(message.params.event as VmEvent);
    }
  }

  private handleClose(): void {
    for (const [, pending] of this.pending) pending.reject(new Error(`VM service closed during ${pending.method}`));
    this.pending.clear();
    this.closeEmitter.fire();
  }
}

/** Disposes every element. */
export function disposeAll(disposables: Disposable[]): void {
  while (disposables.length) disposables.pop()?.dispose();
}
