import type { PackageProfile } from '../project/dependencySync';
import type { ComponentHostParams, ComponentHostResult, ComponentInfo } from '../components/components';
import { ChildProcess, spawn } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';
import { Logger } from '../logger';
import { FramedJsonRpcClient, RpcError } from './framedJsonRpc';

/** 1-based creation location inside a file, or an offset. */
export type SourceTarget = { line: number; column: number } | { offset: number };

export interface ValueDescriptor {
  kind: string;
  source?: string;
  value?: unknown;
  [key: string]: unknown;
}

export interface PropertyInfo {
  name: string;
  type: string;
  editor: string;
  hints?: Record<string, unknown>;
  named?: boolean;
  required: boolean;
  nullable: boolean;
  defaultValue?: string | null;
  documentation?: string | null;
  category: string;
  hasArgument: boolean;
  value?: ValueDescriptor;
  /** Composite values (editor 'object'): nested editable properties. */
  objectType?: string;
  viaCopyWith?: boolean;
  properties?: PropertyInfo[];
}

export interface CopiedWidget {
  source: string;
  imports: { uri: string; prefix?: string }[];
  className: string;
}

export interface IconInfo {
  name: string;
  codePoint: number;
  fontFamily?: string | null;
  fontPackage?: string | null;
}

export interface SlotInfo {
  name: string;
  kind: 'single' | 'list' | 'builder';
  type: string;
  required: boolean;
  nullable: boolean;
  occupied: boolean;
  documentation?: string | null;
  children?: Record<string, unknown>[];
}

export interface WidgetDescription {
  path: string;
  node: {
    className: string;
    constructor?: string | null;
    displayName: string;
    library?: string | null;
    offset: number;
    end: number;
    line: number;
    column: number;
    kind: 'static' | 'conditional' | 'generated';
    /** Classes this widget can be converted to (Row↔Column, animated…). */
    conversions?: string[];
    isConst: boolean;
    hasExplicitConst: boolean;
    documentation?: string | null;
  };
  parent: Record<string, unknown> | null;
  properties: PropertyInfo[];
  slots: SlotInfo[];
  events: PropertyInfo[];
  categories: string[];
  limitations: string[];
}

export type EditResult =
  | {
      status: 'ok';
      path: string;
      label: string;
      newContent: string;
      edit: { offset: number; length: number; replacement: string };
      formatted: boolean;
      constRepaired: boolean;
      anchor?: { offset: number; line: number; column: number };
    }
  | { status: 'noChange'; path: string; label: string }
  | { status: 'needsDecision'; path: string; message: string; options: { id: string; label: string; description?: string }[] }
  | { status: 'refused'; path: string; code: string; message: string; data?: any }
  | { status: 'rejected'; path: string; label: string; message: string; diagnostics: { code: string; message: string; line: number; column: number }[] };

export interface WidgetDefinitionInfo {
  id: string;
  className: string;
  constructor?: string | null;
  displayName: string;
  category: string;
  group: string;
  source: 'sdk' | 'project' | 'package';
  importId: string;
  package?: string;
  canWrap: boolean;
  defaultSlot?: string;
  icon?: string;
  description?: string;
  requiredInputs: { name: string; type: string; documentation?: string; suggestion?: string }[];
  hasPreview?: boolean;
}

/** A value a property can be bound to (§20), as listed by the engine. */
export interface BindingCandidate {
  /** Sent back to `bindProperty`. */
  id: string;
  /** Dart written into the property. */
  expression: string;
  /** What the value is (`context.watch<Cart>().total`). */
  label: string;
  group: string;
  type: string;
  /** The UI rebuilds when the value changes. */
  reactive: boolean;
  /** `toString` / `default` / `toDouble` adaptation, if any. */
  conversion?: string;
  note?: string;
  /** e.g. `ValueListenableBuilder(cliques)` when binding wraps the widget. */
  wrapsWith?: string;
}

/** A state-management action for an event (setState, provider, bloc…). */
export interface StateActionInfo {
  id: string;
  label: string;
  group: string;
  /** Generated Dart (arguments shown as ‹name›). */
  code: string;
  arguments: { name: string; type: string }[];
}

export interface Palette {
  widgets: WidgetDefinitionInfo[];
  packages: { name: string; version?: string; discovered: boolean; resolved: boolean }[];
}

/** The code engine operations used by the IDE (interface segregation: views
 *  and the session depend on this, not on the process plumbing). */
export interface CodeEngine {
  describeWidget(file: string, content: string | undefined, target: SourceTarget): Promise<WidgetDescription>;
  outline(file: string, content?: string): Promise<Record<string, unknown>>;
  edit(file: string, content: string | undefined, operation: string, params: Record<string, unknown>): Promise<EditResult>;
  palette(): Promise<Palette>;
  discoverPackage(name: string): Promise<WidgetDefinitionInfo[]>;
  wrappers(): Promise<WidgetDefinitionInfo[]>;
  icons(className: 'Icons' | 'CupertinoIcons'): Promise<IconInfo[]>;
  copyWidget(file: string, content: string | undefined, target: SourceTarget): Promise<CopiedWidget>;
  generatePreviews(): Promise<{ path: string; count: number; ids: string[]; dropped: string[] }>;
  routes(): Promise<{ routes: { kind: 'named' | 'goRouter'; path: string; name?: string; file: string; line: number }[]; usesGoRouter: boolean }>;
  /** What the engine learned from each dependency (inferred, no configuration). */
  packages(): Promise<{ packages: PackageProfile[] }>;
  bindings(file: string, content: string | undefined, target: SourceTarget, name: string, path: string[]): Promise<{ type: string; candidates: BindingCandidate[] }>;
  eventActions(file: string, content: string | undefined, target: SourceTarget): Promise<{ adapters: string[]; actions: StateActionInfo[] }>;
  projectInfo(): Promise<Record<string, any>>;
  generateEntrypoint(target?: string): Promise<{ path: string; relativePath: string; runtimeDependencyPresent: boolean }>;
  /** Component Session host (`.dart_tool/flutter_designer/component_main.dart`). */
  componentHost(params: ComponentHostParams): Promise<ComponentHostResult>;
  /** The project's component index, optionally filtered by text or file. */
  components(filter?: { query?: string; file?: string }): Promise<ComponentInfo[]>;
  filesChanged(files: string[]): Promise<void>;
}

/** How to launch the engine process. */
export interface EngineLaunch {
  command: string;
  args: string[];
  cwd?: string;
}

type EngineLocation = { kind: 'package'; dir: string } | { kind: 'exe'; path: string };

/** Finds the engine: an explicit executable or package folder, the monorepo sources, or the AOT binary bundled in the extension. */
function locateEngine(opts: { configured?: string; extensionPath: string }): EngineLocation {
  const exeName = process.platform === 'win32' ? 'designer_code_engine.exe' : 'designer_code_engine';
  // Development (monorepo sources) wins over the bundled AOT binary, which
  // may be stale; an installed VSIX has no monorepo next to it.
  const candidates = [
    opts.configured,
    path.join(opts.extensionPath, '..', 'designer_code_engine'),
    path.join(opts.extensionPath, 'engine', exeName),
  ].filter((c): c is string => !!c);
  for (const candidate of candidates) {
    if (!fs.existsSync(candidate)) continue;
    if (fs.statSync(candidate).isDirectory()) {
      if (fs.existsSync(path.join(candidate, 'pubspec.yaml'))) return { kind: 'package', dir: path.resolve(candidate) };
      continue;
    }
    return { kind: 'exe', path: path.resolve(candidate) };
  }
  throw new Error('Flutter Designer code engine not found. Set "flutterDesigner.engine.path".');
}

/** How the extension launches the engine daemon (JSON-RPC over stdio). */
export function resolveEngineLaunch(opts: { configured?: string; extensionPath: string; dartExecutable: string; dartSdk?: string }): EngineLaunch {
  const sdkArgs = opts.dartSdk ? ['--sdk', opts.dartSdk] : [];
  const engine = locateEngine(opts);
  return engine.kind === 'package'
    ? { command: opts.dartExecutable, args: ['run', 'designer_code_engine', ...sdkArgs], cwd: engine.dir }
    : { command: engine.path, args: sdkArgs };
}

/**
 * The engine's MCP server for AI agents, as a self-contained command (no
 * working directory needed), suitable for `.mcp.json` and VS Code's MCP
 * registry.
 */
export function resolveAgentServerLaunch(
  opts: { configured?: string; extensionPath: string; dartExecutable: string; dartSdk?: string },
  projectRoot: string,
): { command: string; args: string[] } {
  const tail = ['mcp', '--project', projectRoot, ...(opts.dartSdk ? ['--sdk', opts.dartSdk] : [])];
  const engine = locateEngine(opts);
  if (engine.kind === 'exe') return { command: engine.path, args: tail };
  return {
    command: opts.dartExecutable,
    args: [
      `--packages=${path.join(engine.dir, '.dart_tool', 'package_config.json')}`,
      path.join(engine.dir, 'bin', 'designer_code_engine.dart'),
      ...tail,
    ],
  };
}

/** Engine running as a child process speaking JSON-RPC on stdio. */
export class CodeEngineProcess implements CodeEngine {
  private constructor(
    private readonly child: ChildProcess,
    private readonly rpc: FramedJsonRpcClient,
    private readonly logger: Logger,
  ) {}

  static async start(launch: EngineLaunch, projectRoot: string, dartSdk: string | undefined, logger: Logger): Promise<CodeEngineProcess> {
    logger.info(`Starting code engine: ${launch.command} ${launch.args.join(' ')}${launch.cwd ? ` (in ${launch.cwd})` : ''}`);
    const child = spawn(launch.command, launch.args, {
      cwd: launch.cwd,
      stdio: ['pipe', 'pipe', 'pipe'],
      shell: process.platform === 'win32' && !launch.command.endsWith('.exe'),
      windowsHide: true,
    });
    const rpc = new FramedJsonRpcClient((data) => child.stdin!.write(data), logger);
    child.stdout!.on('data', (chunk: Buffer) => rpc.receive(chunk));
    child.stderr!.on('data', (chunk: Buffer) => {
      for (const line of chunk.toString().split(/\r?\n/)) if (line.trim()) logger.trace(line.trim());
    });
    child.on('exit', (code) => {
      logger.warn(`Code engine exited (${code}).`);
      rpc.close(`Code engine exited with code ${code}`);
    });
    child.on('error', (error) => {
      logger.error('Failed to start the code engine', error);
      rpc.close(error.message);
    });
    const engine = new CodeEngineProcess(child, rpc, logger);
    const info = await rpc.request<Record<string, unknown>>('initialize', { projectRoot, sdkPath: dartSdk });
    logger.info(`Code engine ${info.engineVersion} ready (protocol ${info.protocolVersion}).`);
    return engine;
  }

  describeWidget(file: string, content: string | undefined, target: SourceTarget): Promise<WidgetDescription> {
    return this.rpc.request('describeWidget', { file, content, target });
  }

  outline(file: string, content?: string): Promise<Record<string, unknown>> {
    return this.rpc.request('outline', { file, content });
  }

  edit(file: string, content: string | undefined, operation: string, params: Record<string, unknown>): Promise<EditResult> {
    return this.rpc.request('edit', { file, content, operation, params });
  }

  palette(): Promise<Palette> {
    return this.rpc.request('palette');
  }

  discoverPackage(name: string): Promise<WidgetDefinitionInfo[]> {
    return this.rpc.request('discoverPackage', { package: name });
  }

  wrappers(): Promise<WidgetDefinitionInfo[]> {
    return this.rpc.request('wrappers');
  }

  icons(className: 'Icons' | 'CupertinoIcons'): Promise<IconInfo[]> {
    return this.rpc.request('icons', { className });
  }

  copyWidget(file: string, content: string | undefined, target: SourceTarget): Promise<CopiedWidget> {
    return this.rpc.request('copyWidget', { file, content, target });
  }

  generatePreviews(): Promise<{ path: string; count: number; ids: string[]; dropped: string[] }> {
    return this.rpc.request('generatePreviews');
  }

  routes(): Promise<{ routes: { kind: 'named' | 'goRouter'; path: string; name?: string; file: string; line: number }[]; usesGoRouter: boolean }> {
    return this.rpc.request('routes');
  }

  packages(): Promise<{ packages: PackageProfile[] }> {
    return this.rpc.request('packages');
  }

  bindings(file: string, content: string | undefined, target: SourceTarget, name: string, path: string[]): Promise<{ type: string; candidates: BindingCandidate[] }> {
    return this.rpc.request('bindings', { file, content, target, name, path });
  }

  eventActions(file: string, content: string | undefined, target: SourceTarget): Promise<{ adapters: string[]; actions: StateActionInfo[] }> {
    return this.rpc.request('eventActions', { file, content, target });
  }

  projectInfo(): Promise<Record<string, any>> {
    return this.rpc.request('projectInfo');
  }

  generateEntrypoint(target?: string): Promise<{ path: string; relativePath: string; runtimeDependencyPresent: boolean }> {
    return this.rpc.request('generateEntrypoint', { target });
  }

  componentHost(params: ComponentHostParams): Promise<ComponentHostResult> {
    const { constructorName, ...rest } = params;
    return this.rpc.request('componentHost', { ...rest, constructor: constructorName });
  }

  async components(filter: { query?: string; file?: string } = {}): Promise<ComponentInfo[]> {
    return (await this.rpc.request<{ components: ComponentInfo[] }>('components', filter)).components;
  }

  async filesChanged(files: string[]): Promise<void> {
    await this.rpc.request('filesChanged', { files });
  }

  async dispose(): Promise<void> {
    try {
      await Promise.race([this.rpc.request('shutdown'), new Promise((r) => setTimeout(r, 2000))]);
    } catch {
      // Already gone.
    }
    this.child.kill();
  }
}

export { RpcError };
