import * as fs from 'fs';
import * as path from 'path';

/**
 * Direct dependency names of a pubspec (`dependencies:` and
 * `dev_dependencies:`), read without a YAML library: top-level keys of those
 * two sections. Enough to know which packages must be resolved.
 */
export function pubspecDependencies(pubspec: string): string[] {
  const names: string[] = [];
  let inSection = false;
  for (const raw of pubspec.split(/\r?\n/)) {
    const line = raw.replace(/#.*$/, '');
    if (!line.trim()) continue;
    if (/^\S/.test(line)) {
      inSection = /^(dependencies|dev_dependencies)\s*:/.test(line);
      continue;
    }
    if (!inSection) continue;
    const match = /^ {2}([A-Za-z_][A-Za-z0-9_]*)\s*:/.exec(line);
    if (match) names.push(match[1]);
  }
  return names;
}

/** Packages resolved in `.dart_tool/package_config.json`. */
export function resolvedPackages(packageConfig: string): Set<string> {
  try {
    const parsed = JSON.parse(packageConfig) as { packages?: { name?: string }[] };
    return new Set((parsed.packages ?? []).map((p) => p.name).filter((n): n is string => !!n));
  } catch {
    return new Set();
  }
}

export type SyncState =
  | { status: 'upToDate' }
  | { status: 'stale'; missing: string[]; reason: string };

/**
 * Whether `pub get` must run for the project at [root]: package_config
 * missing, older than the pubspec, or lacking a direct dependency.
 */
export function dependencyState(root: string): SyncState {
  const pubspecPath = path.join(root, 'pubspec.yaml');
  const configPath = path.join(root, '.dart_tool', 'package_config.json');
  if (!fs.existsSync(pubspecPath)) return { status: 'upToDate' };
  if (!fs.existsSync(configPath)) return { status: 'stale', missing: [], reason: 'packages were never resolved' };
  const dependencies = pubspecDependencies(fs.readFileSync(pubspecPath, 'utf8'));
  const resolved = resolvedPackages(fs.readFileSync(configPath, 'utf8'));
  const missing = dependencies.filter((d) => !resolved.has(d));
  if (missing.length) return { status: 'stale', missing, reason: `not resolved: ${missing.join(', ')}` };
  if (fs.statSync(pubspecPath).mtimeMs > fs.statSync(configPath).mtimeMs + 1000) {
    return { status: 'stale', missing: [], reason: 'pubspec.yaml changed after the last pub get' };
  }
  return { status: 'upToDate' };
}

/** What the engine learned from one dependency (see the engine's `packages`). */
export interface PackageProfile {
  name: string;
  version?: string | null;
  direct: boolean;
  widgetCount: number;
  widgets: string[];
  state: { lookups: string[]; keys: string[]; wrappers: string[]; registered: string[] };
  accessors: string[];
  recipes: string[];
}

/** One line for notifications and tree items. */
export function profileSummary(profile: PackageProfile): string {
  const parts: string[] = [];
  if (profile.widgetCount) parts.push(`${profile.widgetCount} widgets`);
  const lookups = [...profile.state.lookups, ...profile.state.keys];
  if (lookups.length) parts.push(`state: ${lookups.join(', ')}`);
  if (profile.state.wrappers.length) parts.push(`rebuilds with ${profile.state.wrappers.join(', ')}`);
  if (profile.state.registered.length) parts.push(`app registers ${profile.state.registered.join(', ')}`);
  if (profile.accessors.length) parts.push(`${profile.accessors.length} context values`);
  if (profile.recipes.length) parts.push(`recipes: ${profile.recipes.join(', ')}`);
  return parts.length ? parts.join(' · ') : 'nothing designer-relevant found';
}

/** Profiles that are new or whose version changed since [previous]. */
export function changedProfiles(previous: PackageProfile[] | undefined, current: PackageProfile[]): PackageProfile[] {
  if (!previous) return [];
  const before = new Map(previous.map((p) => [p.name, p.version ?? '']));
  return current.filter((p) => p.direct && before.get(p.name) !== (p.version ?? ''));
}
