/**
 * Component Designer (core, no VS Code): the component index and Component
 * Session hosts produced by the engine, and the pure decisions the IDE makes
 * about them (what to say when a host cannot be built, which components a
 * file declares, recents ordering).
 */

export type ComponentKind = 'component' | 'screen' | 'layout' | 'structural' | 'infrastructure' | 'advanced' | 'preview';
/** `app` = Application Context: the app's own main() runs and the component is pushed over its navigator. */
export type HostEnvironmentId = 'auto' | 'material' | 'cupertino' | 'minimal' | 'app';
/** What the user asked for: run it, design it, or debug it. */
export type ComponentLaunchMode = 'preview' | 'design' | 'debug';

export interface ComponentParameter {
  name: string;
  type: string;
  required: boolean;
  named: boolean;
  default?: string;
}

/** One entry of the project's component index (engine `components`). */
export interface ComponentInfo {
  id: string;
  name: string;
  kind: ComponentKind;
  package: string;
  category: string;
  file: string;
  /** 1-based line of the class declaration. */
  line: number;
  supertypes: string[];
  parameters: ComponentParameter[];
  required: { name: string; type: string }[];
  previewable: boolean;
  missing?: string[];
  scenarios: string[];
}

export interface ComponentScenarioInfo {
  name: string;
  arguments?: Record<string, string>;
  preview?: { function: string; library: string };
}

export interface ComponentRequirementInfo {
  type: string;
  via: string;
  package: string;
}

export interface ComponentHostParams {
  file: string;
  name: string;
  environment?: HostEnvironmentId;
  scenario?: string;
  arguments?: Record<string, string>;
  /** Named constructor to use (engine param `constructor`). */
  constructorName?: string;
  /** The app's entrypoint (Application Context). */
  target?: string;
}

/** Engine `componentHost`: the generated `.dart_tool/flutter_designer/component_main.dart`. */
export interface ComponentHostResult {
  ok: boolean;
  reason?: 'missingArguments' | 'invalidHost';
  component: string;
  file: string;
  kind: ComponentKind;
  environment: Exclude<HostEnvironmentId, 'auto'>;
  environments: HostEnvironmentId[];
  scenario: string;
  scenarios: ComponentScenarioInfo[];
  requirements: ComponentRequirementInfo[];
  arguments?: Record<string, { value: string; source: 'generated' | 'designTimeData' }>;
  /** `name: Type` of required parameters nothing could provide. */
  missing?: string[];
  problems?: string[];
  path: string;
  relativePath: string;
  runtimeDependencyPresent: boolean;
  /** `application` when the component runs inside the app's own context. */
  context: 'application' | 'isolated';
  /** Why this environment (requested, or what the designer deduced). */
  environmentReason: string;
  /** Design system of the page around the component. */
  page: Exclude<HostEnvironmentId, 'auto' | 'app'>;
  content?: string;
  previews?: { count: number; dropped: string[] };
}

/** `fonte: Fonte` → `{ name: 'fonte', type: 'Fonte' }`. */
export function parseMissing(entry: string): { name: string; type: string } {
  const colon = entry.indexOf(':');
  return colon < 0 ? { name: entry.trim(), type: '' } : { name: entry.substring(0, colon).trim(), type: entry.substring(colon + 1).trim() };
}

/** One readable sentence for a host the engine could not build. */
export function describeHostFailure(result: ComponentHostResult): string {
  if (result.reason === 'missingArguments') {
    const names = (result.missing ?? []).map((m) => parseMissing(m).name).join(', ');
    return `${result.component} needs design-time values for: ${names}.`;
  }
  const problems = (result.problems ?? []).slice(0, 3).join('; ');
  return `The preview host for ${result.component} does not compile: ${problems || 'unknown error'}.`;
}

/**
 * What a component reads from its surroundings, for the error panel (§29):
 * `CarrinhoBadge requires: CartModel (context.watch<CartModel>())`.
 */
export function describeRequirements(component: string, requirements: ComponentRequirementInfo[]): string | undefined {
  if (requirements.length === 0) return undefined;
  return `${component} requires: ${requirements.map((r) => `${r.type} (${r.via})`).join(', ')}. ` +
    'Provide them with a wrapper in flutter_designer.yaml (wrappers:) or a scenario.';
}

/** Recents first (most recent first), then the rest by name. */
export function orderByRecent<T extends { id: string; name: string }>(items: T[], recents: string[]): T[] {
  const rank = new Map(recents.map((id, i) => [id, i] as const));
  return [...items].sort((a, b) => {
    const ra = rank.get(a.id);
    const rb = rank.get(b.id);
    if (ra !== undefined || rb !== undefined) return (ra ?? Number.MAX_SAFE_INTEGER) - (rb ?? Number.MAX_SAFE_INTEGER);
    return a.name.localeCompare(b.name);
  });
}

/** Adds [id] to the front of [recents], without duplicates, capped. */
export function pushRecent(recents: string[], id: string, max = 10): string[] {
  return [id, ...recents.filter((r) => r !== id)].slice(0, max);
}

/** Kinds that make sense to run on their own (CodeLens, search). */
export function isRunnable(kind: ComponentKind): boolean {
  return kind === 'component' || kind === 'screen' || kind === 'layout' || kind === 'preview';
}

/** 0-based line of `class Name` in [text]. */
export function declarationLine(text: string, name: string): number | undefined {
  const match = new RegExp(`^[ \\t]*(?:(?:abstract|base|final|sealed|interface|mixin)\\s+)*class\\s+${name}\\b`, 'm').exec(text);
  return match ? text.substring(0, match.index).split('\n').length - 1 : undefined;
}
