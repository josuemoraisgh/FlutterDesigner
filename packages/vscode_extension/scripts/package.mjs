// Builds an installable VSIX:
//  1. AOT-compiles the code engine into engine/ (no `dart run` at runtime),
//  2. bundles a copy of flutter_designer_runtime into runtime/ (used by
//     "Enable Designer in This Project"),
//  3. compiles the extension and webview,
//  4. runs `vsce package`.
import { execFileSync } from 'node:child_process';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';

const extension = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const packages = path.resolve(extension, '..');
const win = process.platform === 'win32';
const run = (command, args, cwd) => execFileSync(command, args, { cwd, stdio: 'inherit', shell: win });

console.log('• Compiling the code engine (AOT)…');
fs.mkdirSync(path.join(extension, 'engine'), { recursive: true });
run('dart', ['compile', 'exe', 'bin/designer_code_engine.dart', '-o', path.join(extension, 'engine', win ? 'designer_code_engine.exe' : 'designer_code_engine')],
  path.join(packages, 'designer_code_engine'));

console.log('• Bundling flutter_designer_runtime…');
const runtimeSource = path.join(packages, 'flutter_designer_runtime');
const runtimeTarget = path.join(extension, 'runtime', 'flutter_designer_runtime');
fs.rmSync(runtimeTarget, { recursive: true, force: true });
fs.mkdirSync(runtimeTarget, { recursive: true });
for (const entry of ['lib', 'pubspec.yaml', 'README.md', 'analysis_options.yaml', 'LICENSE']) {
  const from = path.join(runtimeSource, entry);
  if (fs.existsSync(from)) fs.cpSync(from, path.join(runtimeTarget, entry), { recursive: true });
}

console.log('• Building the extension…');
run('npm', ['run', 'build'], extension);

console.log('• Packaging…');
run('npx', ['--yes', '@vscode/vsce', 'package', '--skip-license', '--allow-star-activation'], extension);
