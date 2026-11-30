/** Logging abstraction (VS Code LogOutputChannel in the extension, console in tests). */
export interface Logger {
  trace(message: string): void;
  info(message: string): void;
  warn(message: string): void;
  error(message: string, error?: unknown): void;
}

export class ConsoleLogger implements Logger {
  constructor(private readonly prefix = '[designer]', private readonly verbose = false) {}

  trace(message: string): void {
    if (this.verbose) console.log(`${this.prefix} ${message}`);
  }

  info(message: string): void {
    console.log(`${this.prefix} ${message}`);
  }

  warn(message: string): void {
    console.warn(`${this.prefix} ${message}`);
  }

  error(message: string, error?: unknown): void {
    console.error(`${this.prefix} ${message}`, error ?? '');
  }
}

export const silentLogger: Logger = {
  trace: () => undefined,
  info: () => undefined,
  warn: () => undefined,
  error: () => undefined,
};

export function describeError(error: unknown): string {
  if (error instanceof Error) return error.message;
  return typeof error === 'string' ? error : JSON.stringify(error);
}
