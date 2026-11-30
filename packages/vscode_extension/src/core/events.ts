/** Minimal disposable (structurally compatible with vscode.Disposable). */
export interface Disposable {
  dispose(): void;
}

/** A subscribable event (structurally compatible with vscode.Event). */
export type Event<T> = (listener: (value: T) => void) => Disposable;

/**
 * Tiny event emitter so the core layer does not depend on the `vscode`
 * module (it runs in plain Node for tests and the end-to-end harness).
 */
export class Emitter<T> implements Disposable {
  private listeners = new Set<(value: T) => void>();

  readonly event: Event<T> = (listener) => {
    this.listeners.add(listener);
    return { dispose: () => this.listeners.delete(listener) };
  };

  fire(value: T): void {
    for (const listener of [...this.listeners]) {
      try {
        listener(value);
      } catch (error) {
        // A faulty listener must not break the others.
        console.error('[flutter-designer] listener error', error);
      }
    }
  }

  dispose(): void {
    this.listeners.clear();
  }
}

/** Resolves when [event] fires a value matching [predicate] (or rejects on timeout). */
export function waitForEvent<T>(event: Event<T>, predicate: (value: T) => boolean, timeoutMs: number, what = 'event'): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => {
      subscription.dispose();
      reject(new Error(`Timed out after ${timeoutMs}ms waiting for ${what}`));
    }, timeoutMs);
    const subscription = event((value) => {
      if (!predicate(value)) return;
      clearTimeout(timer);
      subscription.dispose();
      resolve(value);
    });
  });
}
