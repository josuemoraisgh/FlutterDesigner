import { spawn } from 'node:child_process';

export interface RunningApp {
  wsUri: string;
  appId: string;
  stop: () => Promise<void>;
}

/**
 * `flutter run --machine -t <target>` for end-to-end tests: resolves with the
 * VM service URI once the app started. Retries the Flutter 3.50 Windows
 * native build race (C1083) — the next attempt finds the unpack stamp
 * current and builds cleanly.
 */
export async function flutterRun(options: { cwd: string; target: string; device: string; extraArgs: string[]; trace?: (m: string) => void }, attempt = 1): Promise<RunningApp> {
  const proc = spawn('flutter', ['run', '-d', options.device, '--machine', ...options.extraArgs, '-t', options.target], {
    cwd: options.cwd,
    shell: true,
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  let wsUri = '';
  let appId = '';
  let buffer = '';
  const transcript: string[] = [];
  try {
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('flutter run did not start in time')), 300000);
      proc.stdout!.on('data', (chunk: Buffer) => {
        buffer += chunk.toString();
        let nl: number;
        while ((nl = buffer.indexOf('\n')) >= 0) {
          const line = buffer.substring(0, nl).trim();
          buffer = buffer.substring(nl + 1);
          if (!line.startsWith('[{')) {
            if (line) transcript.push(line);
            continue;
          }
          for (const m of JSON.parse(line) as any[]) {
            if (m.event === 'app.debugPort') wsUri = m.params.wsUri;
            if (m.event === 'app.start') appId = m.params.appId;
            if (m.event === 'app.progress' && m.params.message) options.trace?.(m.params.message);
            if (m.event === 'app.started') {
              clearTimeout(timer);
              resolve();
            }
            if (m.event === 'app.stop' && !wsUri) reject(new Error(`App stopped during startup:\n${transcript.slice(-25).join('\n')}`));
          }
        }
      });
      proc.stderr!.on('data', (c: Buffer) => transcript.push(c.toString().trim()));
      proc.on('exit', (code) => reject(new Error(`flutter run exited (${code}):\n${transcript.slice(-25).join('\n')}`)));
    });
  } catch (error) {
    proc.kill();
    if (String(error).includes('C1083') && attempt < 3) {
      console.log(`  native build race (C1083) on attempt ${attempt}; retrying…`);
      return flutterRun(options, attempt + 1);
    }
    throw error;
  }
  return {
    wsUri,
    appId,
    stop: async () => {
      try {
        proc.stdin!.write(JSON.stringify([{ id: 1, method: 'app.stop', params: { appId } }]) + '\n');
        await new Promise((r) => setTimeout(r, 3000));
      } finally {
        proc.kill();
      }
    },
  };
}
