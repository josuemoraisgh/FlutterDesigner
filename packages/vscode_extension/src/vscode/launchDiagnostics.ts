import * as vscode from 'vscode';
import { Logger } from '../core/logger';

/** A known launch failure recognizable from the debug output. */
interface LaunchProblem {
  id: string;
  pattern: RegExp;
  message: string;
  action: string;
  fix: () => Promise<void>;
  /** Benign/transient problems are retried once automatically. */
  autoRetry?: boolean;
}

/**
 * Watches the output of designer debug sessions and turns known toolchain
 * failures into one-click fixes instead of a cryptic "App failed to start".
 */
export function registerLaunchDiagnostics(logger: Logger): vscode.Disposable {
  const problems: LaunchProblem[] = [
    {
      id: 'impellerNoGpu',
      pattern: /Impeller backend does not support software rendering|Failed to initialize EGL via ANGLE/,
      message:
        'The app could not create a GPU surface (common in RDP/VM sessions) and Impeller has no software fallback. Run design sessions with the Skia renderer?',
      action: 'Use --no-enable-impeller',
      fix: async () => {
        const config = vscode.workspace.getConfiguration('flutterDesigner');
        const args = config.get<string[]>('extraRunArgs', []);
        if (!args.includes('--no-enable-impeller')) {
          await config.update('extraRunArgs', [...args, '--no-enable-impeller'], vscode.ConfigurationTarget.Workspace);
        }
        await vscode.commands.executeCommand('flutterDesigner.startDesignSession');
      },
    },
    {
      id: 'windowsWrapperRace',
      pattern: /error C1083: Cannot open source file: .*cpp_client_wrapper/,
      message: "Flutter's Windows native build hit a known race while unpacking cpp_client_wrapper. Retrying usually succeeds.",
      action: 'Retry',
      autoRetry: true,
      fix: async () => {
        await vscode.commands.executeCommand('flutterDesigner.startDesignSession');
      },
    },
  ];

  const seen = new Map<string, Set<string>>();
  let lastAutoRetry = 0;
  return vscode.debug.registerDebugAdapterTrackerFactory('dart', {
    createDebugAdapterTracker(session) {
      if (!session.configuration.flutterDesigner) return undefined;
      const found = new Set<string>();
      seen.set(session.id, found);
      let started = false;
      return {
        onDidSendMessage(message: any) {
          if (message?.type !== 'event') return;
          if (message.event === 'flutter.appStarted') started = true;
          if (message.event !== 'output' || typeof message.body?.output !== 'string') return;
          for (const problem of problems) {
            if (!found.has(problem.id) && problem.pattern.test(message.body.output)) found.add(problem.id);
          }
        },
        onExit() {
          seen.delete(session.id);
          if (started) return;
          const problem = problems.find((p) => found.has(p.id));
          if (!problem) return;
          logger.warn(`Design session failed to start: ${problem.id}`);
          if (problem.autoRetry && Date.now() - lastAutoRetry > 120000) {
            lastAutoRetry = Date.now();
            vscode.window.setStatusBarMessage('Flutter Designer: transient Windows build race — retrying…', 10000);
            void problem.fix();
            return;
          }
          void vscode.window.showWarningMessage(problem.message, problem.action).then((choice) => {
            if (choice === problem.action) void problem.fix();
          });
        },
      };
    },
  });
}
