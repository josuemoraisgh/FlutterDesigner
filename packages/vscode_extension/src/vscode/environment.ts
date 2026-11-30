import { execFileSync } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';

/** Flutter/Dart SDK locations used to run the engine and the analyzer. */
export interface ToolchainPaths {
  flutterRoot?: string;
  dartExecutable: string;
  dartSdk?: string;
}

/**
 * Finds the Flutter SDK: our setting, Dart-Code's `dart.flutterSdkPath`,
 * FLUTTER_ROOT, then `flutter` on PATH.
 */
export function resolveToolchain(): ToolchainPaths {
  const exe = process.platform === 'win32' ? '.exe' : '';
  const candidates: (string | undefined)[] = [
    vscode.workspace.getConfiguration('flutterDesigner').get<string>('flutterSdkPath'),
    vscode.workspace.getConfiguration('dart').get<string>('flutterSdkPath'),
    process.env.FLUTTER_ROOT,
    flutterFromPath(),
  ];
  for (const root of candidates) {
    if (!root) continue;
    const dartSdk = path.join(root, 'bin', 'cache', 'dart-sdk');
    if (fs.existsSync(path.join(dartSdk, 'bin', `dart${exe}`))) {
      return { flutterRoot: root, dartExecutable: path.join(dartSdk, 'bin', `dart${exe}`), dartSdk };
    }
  }
  return { dartExecutable: 'dart' };
}

function flutterFromPath(): string | undefined {
  try {
    const command = process.platform === 'win32' ? 'where' : 'which';
    const out = execFileSync(command, ['flutter'], { encoding: 'utf8', windowsHide: true }).split(/\r?\n/)[0]?.trim();
    return out ? path.dirname(path.dirname(fs.realpathSync(out))) : undefined;
  } catch {
    return undefined;
  }
}

/** Folder containing pubspec.yaml for [uri] (walking up), if any. */
export function findProjectRoot(uri: vscode.Uri | undefined): string | undefined {
  const start = uri?.fsPath;
  if (start) {
    let dir = fs.existsSync(start) && fs.statSync(start).isDirectory() ? start : path.dirname(start);
    for (;;) {
      if (fs.existsSync(path.join(dir, 'pubspec.yaml'))) return dir;
      const parent = path.dirname(dir);
      if (parent === dir) break;
      dir = parent;
    }
  }
  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    if (fs.existsSync(path.join(folder.uri.fsPath, 'pubspec.yaml'))) return folder.uri.fsPath;
  }
  return undefined;
}
