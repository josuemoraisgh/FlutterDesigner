/**
 * Launches the installed VS Code with an isolated profile, the development
 * build of this extension and the user's installed extensions (Dart-Code),
 * then runs ./suite.ts inside the extension host.
 *
 * Usage: node out/test/vscode/runVsCodeTests.js [--code <path-to-Code.exe>] [--no-impeller]
 */
import { runTests } from '@vscode/test-electron';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';

async function main(): Promise<void> {
  const args = process.argv;
  const codeIndex = args.indexOf('--code');
  const vscodeExecutablePath =
    codeIndex >= 0 ? args[codeIndex + 1] : process.platform === 'win32' ? 'C:\\Program Files\\Microsoft VS Code\\Code.exe' : undefined;
  const extensionDevelopmentPath = path.resolve(__dirname, '..', '..', '..');
  const extensionTestsPath = path.resolve(__dirname, 'suite.js');
  const app = path.resolve(extensionDevelopmentPath, '..', '..', 'examples', 'cadastro_app');
  const userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'fd-vscode-'));
  fs.mkdirSync(path.join(userDataDir, 'User'), { recursive: true });
  fs.writeFileSync(
    path.join(userDataDir, 'User', 'settings.json'),
    JSON.stringify(
      {
        'flutterDesigner.extraRunArgs': args.includes('--no-impeller') ? ['--no-enable-impeller'] : [],
        'flutterDesigner.deviceId': 'windows',
        'dart.checkForSdkUpdates': false,
        'dart.showTodos': false,
        'telemetry.telemetryLevel': 'off',
        'security.workspace.trust.enabled': false,
        'extensions.autoUpdate': false,
      },
      null,
      2,
    ),
  );
  process.env.FLUTTER_DESIGNER_LOG_TO_CONSOLE = '1';
  await runTests({
    vscodeExecutablePath,
    extensionDevelopmentPath,
    extensionTestsPath,
    extensionTestsEnv: { FLUTTER_DESIGNER_LOG_TO_CONSOLE: '1' },
    launchArgs: [app, '--user-data-dir', userDataDir, '--extensions-dir', path.join(os.homedir(), '.vscode', 'extensions'), '--disable-workspace-trust'],
  });
}

main().catch((error) => {
  console.error('VS Code integration tests failed:', error);
  process.exit(1);
});
