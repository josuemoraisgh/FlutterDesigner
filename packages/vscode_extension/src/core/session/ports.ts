import * as fs from 'fs/promises';

/**
 * Text documents as the IDE sees them (including unsaved changes).
 * VS Code implementation: WorkspaceEdit + save (undoable in the editor too).
 */
export interface DocumentStore {
  read(path: string): Promise<string>;
  /**
   * Replaces the content with [next] if it still equals [expected] (applying
   * only the minimal changed range). Returns false on conflict.
   */
  replace(path: string, expected: string, next: string): Promise<boolean>;
  save(path: string): Promise<void>;
}

/** Plain file system implementation (headless harness, tests). */
export class FileDocumentStore implements DocumentStore {
  async read(path: string): Promise<string> {
    return fs.readFile(path, 'utf8');
  }

  async replace(path: string, expected: string, next: string): Promise<boolean> {
    const current = await this.read(path);
    if (current !== expected) return false;
    await fs.writeFile(path, next, 'utf8');
    return true;
  }

  async save(): Promise<void> {
    // Written synchronously by replace().
  }
}

export interface Choice {
  id: string;
  label: string;
  description?: string;
}

/** User prompts and notifications needed by the session. */
export interface UserInteraction {
  pick(message: string, options: Choice[]): Promise<string | undefined>;
  input(prompt: string, placeholder?: string, value?: string): Promise<string | undefined>;
  info(message: string): void;
  error(message: string): void;
  openSource(location: { path: string; line: number; column: number }): Promise<void>;
  focusProperties(): void;
  /** Mirrors copied widget source to the system clipboard (optional). */
  writeClipboard?(text: string): Promise<void>;
}

/** Non-interactive implementation: answers from a script (tests/automation). */
export class ScriptedInteraction implements UserInteraction {
  readonly messages: { level: 'info' | 'error'; text: string }[] = [];

  constructor(
    private readonly answers: { pick?: (message: string, options: Choice[]) => string | undefined; input?: (prompt: string) => string | undefined } = {},
  ) {}

  async pick(message: string, options: Choice[]): Promise<string | undefined> {
    return this.answers.pick?.(message, options);
  }

  async input(prompt: string): Promise<string | undefined> {
    return this.answers.input?.(prompt);
  }

  info(message: string): void {
    this.messages.push({ level: 'info', text: message });
  }

  error(message: string): void {
    this.messages.push({ level: 'error', text: message });
  }

  async openSource(): Promise<void> {}

  focusProperties(): void {}
}
