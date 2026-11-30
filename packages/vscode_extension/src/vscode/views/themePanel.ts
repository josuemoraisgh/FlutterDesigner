import * as vscode from 'vscode';
import { Logger, describeError } from '../../core/logger';
import { DesignSession } from '../../core/session/designSession';

const escape = (s: unknown) =>
  String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

const css = (argb: number) => {
  const a = ((argb >>> 24) & 0xff) / 255;
  return `rgba(${(argb >>> 16) & 0xff}, ${(argb >>> 8) & 0xff}, ${argb & 0xff}, ${a.toFixed(3)})`;
};

const hex = (argb: number) => `0x${(argb >>> 0).toString(16).toUpperCase().padStart(8, '0')}`;

/**
 * Theme inspector: the running app's ThemeData (ColorScheme roles,
 * typography, Material 3, brightness), read live by the runtime through the
 * generated theme snapshot. Static HTML (no scripts); refreshes after reloads
 * and viewport/brightness changes.
 */
export class ThemePanel {
  private panel: vscode.WebviewPanel | undefined;
  private subscriptions: { dispose(): void }[] = [];

  constructor(private readonly logger: Logger) {}

  async show(session: DesignSession): Promise<void> {
    if (!this.panel) {
      this.panel = vscode.window.createWebviewPanel('flutterDesigner.theme', 'Flutter Theme', vscode.ViewColumn.Beside, {
        enableScripts: false,
      });
      this.panel.onDidDispose(() => {
        this.panel = undefined;
        for (const s of this.subscriptions) s.dispose();
        this.subscriptions = [];
      });
    }
    for (const s of this.subscriptions) s.dispose();
    this.subscriptions = [
      session.onDidEdit(() => void this.render(session)),
      session.onDidChangeViewport(() => void this.render(session)),
      session.onDidRestart(() => void this.render(session)),
    ];
    this.panel.reveal(vscode.ViewColumn.Beside, true);
    await this.render(session);
  }

  private async render(session: DesignSession): Promise<void> {
    const panel = this.panel;
    if (!panel) return;
    let theme: Record<string, any> | null = null;
    try {
      theme = await session.runtime.getTheme();
    } catch (error) {
      this.logger.warn(`Theme snapshot failed: ${describeError(error)}`);
    }
    panel.webview.html = theme ? this.html(theme, panel.webview.cspSource) : this.empty();
  }

  private empty(): string {
    return `<!DOCTYPE html><html><body style="font-family: var(--vscode-font-family); color: var(--vscode-foreground)">
<p>No Material theme found (the app has no MaterialApp, or the session was started before theme support).</p></body></html>`;
  }

  private html(theme: Record<string, any>, cspSource: string): string {
    const scheme: Record<string, number> = theme.colorScheme ?? {};
    const text: Record<string, { size?: number; weight?: number; family?: string; height?: number } | null> = theme.textTheme ?? {};
    const swatches = Object.entries(scheme)
      .map(
        ([role, argb]) => `<div class="swatch">
  <div class="chip" style="background:${css(argb)}"></div>
  <div><strong>${escape(role)}</strong><br><code>${hex(argb)}</code></div>
</div>`,
      )
      .join('\n');
    const rows = Object.entries(text)
      .filter(([, s]) => s)
      .map(
        ([role, s]) => `<tr><td>${escape(role)}</td><td>${escape(s!.size)}</td><td>${escape(s!.weight)}</td><td>${escape(s!.family ?? 'default')}</td>
<td style="font-size:${Number(s!.size ?? 14)}px;font-weight:${Number(s!.weight ?? 400)}">Aa Bb Cc</td></tr>`,
      )
      .join('\n');
    return `<!DOCTYPE html>
<html lang="en"><head><meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src ${cspSource} 'unsafe-inline';">
<style>
body { font-family: var(--vscode-font-family); color: var(--vscode-foreground); padding: 12px; }
.meta { color: var(--vscode-descriptionForeground); margin-bottom: 12px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); gap: 8px; }
.swatch { display: flex; gap: 8px; align-items: center; }
.chip { width: 36px; height: 36px; border-radius: 6px; border: 1px solid var(--vscode-panel-border); flex: none; }
code { font-size: 0.85em; color: var(--vscode-descriptionForeground); }
table { border-collapse: collapse; margin-top: 8px; }
td { padding: 3px 10px; border-bottom: 1px solid var(--vscode-panel-border); }
h2 { font-size: 1em; text-transform: uppercase; letter-spacing: 0.04em; color: var(--vscode-descriptionForeground); }
</style></head>
<body>
<div class="meta">Material ${theme.useMaterial3 ? '3' : '2'} · ${escape(theme.brightness)} · live from the running app</div>
<h2>ColorScheme</h2>
<div class="grid">${swatches}</div>
<h2>TextTheme</h2>
<table><tr><td><b>Role</b></td><td><b>Size</b></td><td><b>Weight</b></td><td><b>Family</b></td><td></td></tr>${rows}</table>
</body></html>`;
  }
}
