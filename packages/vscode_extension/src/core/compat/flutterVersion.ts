import * as fs from 'fs';
import * as path from 'path';

/**
 * Oldest Flutter release the designer supports and is tested with.
 *
 * Flutter moves exactly the internals the designer relies on (Material to
 * `material_ui` in 3.47, `ChangeNotifier` & co. to `package:listen` in 3.50),
 * so one tested floor is kept instead of an untested range. Raise it when a
 * newer release becomes the tested baseline.
 */
export const MINIMUM_FLUTTER_VERSION = '3.50.0';

export interface FlutterVersion {
  version: string;
  channel?: string;
}

/** Reads the version of the Flutter SDK at [flutterRoot] (no process spawn). */
export function readFlutterVersion(flutterRoot: string): FlutterVersion | undefined {
  const json = path.join(flutterRoot, 'bin', 'cache', 'flutter.version.json');
  try {
    if (fs.existsSync(json)) {
      const data = JSON.parse(fs.readFileSync(json, 'utf8')) as { frameworkVersion?: string; flutterVersion?: string; channel?: string };
      const version = data.frameworkVersion ?? data.flutterVersion;
      if (version) return { version, channel: data.channel };
    }
    const legacy = path.join(flutterRoot, 'version');
    if (fs.existsSync(legacy)) return { version: fs.readFileSync(legacy, 'utf8').trim() };
  } catch {
    // Unreadable metadata: unknown version.
  }
  return undefined;
}

/** Numeric comparison of `major.minor.patch` (pre-release suffixes ignored). */
export function compareVersions(a: string, b: string): number {
  const parts = (v: string) => v.split(/[-+]/)[0].split('.').map((n) => Number.parseInt(n, 10) || 0);
  const [pa, pb] = [parts(a), parts(b)];
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const d = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (d !== 0) return d < 0 ? -1 : 1;
  }
  return 0;
}

export type VersionCheck =
  | { status: 'supported'; version: string }
  | { status: 'unsupported'; version: string; message: string }
  | { status: 'unknown'; message: string };

export function checkFlutterVersion(version: FlutterVersion | undefined, minimum = MINIMUM_FLUTTER_VERSION): VersionCheck {
  if (!version) {
    return { status: 'unknown', message: `Could not determine the Flutter version; Flutter Designer requires Flutter ${minimum} or newer.` };
  }
  if (compareVersions(version.version, minimum) >= 0) return { status: 'supported', version: version.version };
  return {
    status: 'unsupported',
    version: version.version,
    message: `Flutter Designer requires Flutter ${minimum} or newer; this project uses Flutter ${version.version}. Run "flutter upgrade".`,
  };
}
