/* Property editor webview (browser context, no imports). */

interface VsCodeApi {
  postMessage(message: unknown): void;
}
declare function acquireVsCodeApi(): VsCodeApi;

type Json = Record<string, any>;

const vscode = acquireVsCodeApi();
const root = document.getElementById('root')!;
let state: Json | null = null;
let connected = false;
let busy = false;
let filter = '';
const collapsed = new Set<string>(['Advanced']);
const fxMode = new Set<string>();

function el<K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Json = {}, ...children: (Node | string | null | undefined)[]): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on') && typeof value === 'function') node.addEventListener(key.substring(2), value as EventListener);
    else if (key === 'className') node.className = value;
    else if (key === 'value') (node as HTMLInputElement).value = String(value);
    else if (key === 'checked') (node as HTMLInputElement).checked = !!value;
    else node.setAttribute(key, value === true ? '' : String(value));
  }
  for (const child of children) if (child !== null && child !== undefined) node.append(child);
  return node;
}

function send(message: Json): void {
  vscode.postMessage(message);
}

function setProperty(name: string, value: Json, overwriteExpression = false): void {
  send({ type: 'setProperty', name, value, overwriteExpression });
}

/** Debounce per property: number fields/sliders send at most every 200ms. */
const timers = new Map<string, number>();
function debounced(key: string, fn: () => void, ms = 200): void {
  const t = timers.get(key);
  if (t) clearTimeout(t);
  timers.set(key, window.setTimeout(() => {
    timers.delete(key);
    fn();
  }, ms));
}

function argbToHex(argb: number): string {
  return '#' + (argb & 0xffffff).toString(16).padStart(6, '0');
}

function hexToArgb(hex: string, alpha = 0xff): number {
  return ((alpha << 24) >>> 0) + parseInt(hex.slice(1), 16);
}

// ---------------------------------------------------------------------------
// Editors (one function per editor kind: open for extension)
// ---------------------------------------------------------------------------

type Editor = (p: Json, literal: boolean) => HTMLElement;

const editors: Record<string, Editor> = {
  bool: (p) => {
    const current = p.value?.kind === 'literal' ? p.value.value : p.defaultValue === 'true';
    return el('input', {
      type: 'checkbox',
      checked: current,
      onchange: (e: Event) => setProperty(p.name, { kind: 'literal', value: (e.target as HTMLInputElement).checked }, p.value?.kind === 'expression'),
    });
  },
  int: (p) => numberEditor(p, 1),
  double: (p) => numberEditor(p, 0.5),
  string: (p) =>
    el('input', {
      type: 'text',
      value: p.value?.kind === 'literal' ? p.value.value : '',
      placeholder: p.defaultValue ?? '',
      onchange: (e: Event) => setProperty(p.name, { kind: 'literal', value: (e.target as HTMLInputElement).value }, p.value?.kind === 'expression'),
    }),
  enum: (p) => selectEditor(p, p.hints?.values ?? [], 'enum'),
  preset: (p) => selectEditor(p, p.hints?.values ?? [], 'preset'),
  color: (p) => {
    const v = p.value ?? {};
    const argb: number | undefined = v.argb;
    const wrap = el('span', { className: 'color' });
    const swatch = el('input', {
      type: 'color',
      value: argb !== undefined ? argbToHex(argb) : '#000000',
      onchange: (e: Event) => setProperty(p.name, { kind: 'color', argb: hexToArgb((e.target as HTMLInputElement).value, argb !== undefined ? argb >>> 24 : 0xff) }, v.kind === 'expression'),
    });
    const text = el('input', {
      type: 'text',
      className: 'hex',
      value: argb !== undefined ? `0x${(argb >>> 0).toString(16).toUpperCase().padStart(8, '0')}` : '',
      placeholder: '0xAARRGGBB',
      title: v.kind === 'colorRef' ? v.ref : 'ARGB',
      onchange: (e: Event) => {
        const raw = (e.target as HTMLInputElement).value.trim().replace(/^#/, '0xFF');
        const n = Number(raw);
        if (Number.isFinite(n)) setProperty(p.name, { kind: 'color', argb: n }, v.kind === 'expression');
      },
    });
    wrap.append(swatch, text);
    if (v.kind === 'colorRef') wrap.append(el('span', { className: 'muted' }, v.ref));
    return wrap;
  },
  edgeInsets: (p) => {
    const v = p.value?.kind === 'edgeInsets' ? p.value : { left: 0, top: 0, right: 0, bottom: 0, mode: 'all' };
    const wrap = el('span', { className: 'insets' });
    const sides = ['left', 'top', 'right', 'bottom'];
    const inputs = sides.map((side) =>
      el('input', { type: 'number', min: '0', step: '1', value: v[side], title: side, 'aria-label': side }),
    );
    const allInput = el('input', { type: 'number', min: '0', step: '1', value: v.left, title: 'all sides' });
    const commit = (mode: string) => {
      const values: Json = { kind: 'edgeInsets', mode };
      if (mode === 'all') sides.forEach((s) => (values[s] = Number(allInput.value)));
      else sides.forEach((s, i) => (values[s] = Number(inputs[i].value)));
      setProperty(p.name, values, p.value?.kind === 'expression');
    };
    allInput.addEventListener('change', () => commit('all'));
    inputs.forEach((i) => i.addEventListener('change', () => commit('auto')));
    wrap.append(el('label', {}, 'all ', allInput), el('span', { className: 'ltrb' }, ...inputs));
    return wrap;
  },
  duration: (p) =>
    el('input', {
      type: 'number',
      min: '0',
      step: '50',
      value: p.value?.kind === 'duration' ? p.value.milliseconds : '',
      placeholder: 'ms',
      onchange: (e: Event) => setProperty(p.name, { kind: 'duration', milliseconds: Number((e.target as HTMLInputElement).value) }, p.value?.kind === 'expression'),
    }),
  icon: (p) =>
    el('input', {
      type: 'text',
      value: p.value?.kind === 'preset' ? `${p.value.className}.${p.value.value}` : '',
      placeholder: 'Icons.settings',
      onchange: (e: Event) => {
        const [className, name] = (e.target as HTMLInputElement).value.trim().split('.');
        if (className && name) setProperty(p.name, { kind: 'preset', className, value: name }, p.value?.kind === 'expression');
      },
    }),
};

function numberEditor(p: Json, step: number): HTMLElement {
  const literal = p.value?.kind === 'literal' ? p.value.value : '';
  const kind = p.value?.kind === 'preset' ? p.value.value : null;
  return el('input', {
    type: 'number',
    step: String(step),
    value: kind === 'infinity' ? '' : literal,
    placeholder: kind === 'infinity' ? '∞' : p.defaultValue ?? '',
    oninput: (e: Event) => {
      const value = (e.target as HTMLInputElement).value;
      if (value === '' || !Number.isFinite(Number(value))) return;
      debounced(p.name, () => setProperty(p.name, { kind: 'literal', value: Number(value) }, p.value?.kind === 'expression'));
    },
  });
}

function selectEditor(p: Json, values: string[], kind: string): HTMLElement {
  const current = p.value?.kind === kind ? p.value.value : '';
  const select = el(
    'select',
    {
      onchange: (e: Event) => {
        const value = (e.target as HTMLSelectElement).value;
        if (value === '') send({ type: 'removeProperty', name: p.name });
        else setProperty(p.name, { kind, value, className: p.hints?.className }, p.value?.kind === 'expression');
      },
    },
    el('option', { value: '' }, p.hasArgument ? '(remove → default)' : `(default${p.defaultValue ? `: ${p.defaultValue}` : ''})`),
    ...values.map((v) => el('option', { value: v, selected: v === current }, v)),
  );
  (select as HTMLSelectElement).value = current;
  return select;
}

function expressionEditor(p: Json): HTMLElement {
  return el('input', {
    type: 'text',
    className: 'code',
    value: p.value?.source ?? '',
    placeholder: 'Dart expression',
    spellcheck: 'false',
    onchange: (e: Event) => setProperty(p.name, { kind: 'expression', source: (e.target as HTMLInputElement).value }),
  });
}

// ---------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------

function propertyRow(p: Json): HTMLElement {
  const isExpression = p.value?.kind === 'expression';
  const useFx = isExpression || fxMode.has(p.name) || !editors[p.editor];
  const editor = useFx ? expressionEditor(p) : editors[p.editor](p, true);
  const fxToggle =
    editors[p.editor] !== undefined
      ? el(
          'button',
          {
            className: `fx ${useFx ? 'on' : ''}`,
            title: isExpression
              ? 'This value is a Dart expression. Click to switch to a literal editor (the expression will be replaced only when you change the value).'
              : 'Edit as Dart expression',
            onclick: () => {
              if (fxMode.has(p.name) || isExpression) {
                fxMode.delete(p.name);
                if (isExpression) fxMode.add(`literal:${p.name}`);
              } else fxMode.add(p.name);
              render();
            },
          },
          'fx',
        )
      : null;
  const reset =
    p.hasArgument && !p.required
      ? el('button', { className: 'icon', title: 'Remove argument (use default)', onclick: () => send({ type: 'removeProperty', name: p.name }) }, '↺')
      : null;
  const label = el('label', { className: p.hasArgument ? 'set' : '', title: `${p.type}${p.documentation ? `\n\n${p.documentation}` : ''}` }, p.name, p.required ? el('span', { className: 'req' }, '*') : null);
  // A literal editor shown for an expression value must explicitly overwrite.
  if (fxMode.has(`literal:${p.name}`)) {
    const literalEditor = editors[p.editor]({ ...p, value: undefined }, true);
    return el('div', { className: 'row', 'data-name': p.name }, label, el('div', { className: 'editor warn', title: `Replaces ${p.value?.source}` }, literalEditor), fxToggle, reset);
  }
  return el('div', { className: 'row', 'data-name': p.name }, label, el('div', { className: 'editor' }, editor), fxToggle, reset);
}

function eventRow(e: Json): HTMLElement {
  const v = e.value ?? { kind: 'null' };
  const summary =
    v.kind === 'methodRef' ? `→ ${v.method}()` : v.kind === 'closure' ? (v.empty ? '() { }' : 'closure { … }') : v.kind === 'null' ? '—' : v.source;
  return el(
    'div',
    { className: 'row', 'data-name': e.name },
    el('label', { title: `${e.type}${e.documentation ? `\n\n${e.documentation}` : ''}` }, e.name),
    el('div', { className: 'editor' },
      el('input', {
        type: 'text',
        className: 'code',
        value: v.kind === 'null' ? '' : v.source,
        placeholder: 'method name or closure',
        title: summary,
        spellcheck: 'false',
        onchange: (ev: Event) => {
          const source = (ev.target as HTMLInputElement).value.trim();
          if (source) setProperty(e.name, { kind: 'expression', source });
          else send({ type: 'removeProperty', name: e.name });
        },
      }),
    ),
    v.offset !== undefined || v.kind === 'methodRef' ? el('button', { className: 'icon', title: 'Go to code', onclick: () => send({ type: 'openSource', offset: v.offset }) }, '↗') : null,
  );
}

function slotRow(s: Json): HTMLElement {
  const children: Json[] = s.children ?? [];
  const list = el('ul', { className: 'slot-children' });
  const renderEntry = (c: Json, prefix = ''): HTMLElement => {
    if (c.kind === 'widget') {
      return el('li', {}, prefix, el('a', { href: '#', onclick: (ev: Event) => { ev.preventDefault(); send({ type: 'selectSource', line: c.line, column: c.column }); } }, c.displayName ?? c.className));
    }
    if (c.kind === 'if') return el('li', { className: 'flow' }, `if (${c.condition}) `, renderEntry(c.then));
    if (c.kind === 'for') return el('li', { className: 'flow' }, `for (${c.header}) `, renderEntry(c.body));
    if (c.kind === 'spread') return el('li', { className: 'flow' }, `...${c.source}`);
    return el('li', { className: 'flow' }, c.source ?? c.kind);
  };
  children.forEach((c) => list.append(renderEntry(c)));
  return el(
    'div',
    { className: 'slot' },
    el('div', { className: 'slot-head' },
      el('span', { title: s.type }, `${s.name}${s.kind === 'list' ? ' [ ]' : s.kind === 'builder' ? ' ƒ' : ''}`),
      s.kind !== 'builder' ? el('button', { className: 'icon', title: `Insert a widget into ${s.name}`, onclick: () => send({ type: 'insertIntoSlot', slot: s.name }) }, '+') : null,
    ),
    children.length ? list : el('div', { className: 'muted small' }, s.occupied ? '' : 'empty'),
  );
}

function section(title: string, rows: HTMLElement[]): HTMLElement | null {
  if (!rows.length) return null;
  const open = !collapsed.has(title) || filter !== '';
  return el(
    'section',
    {},
    el('h3', { onclick: () => { collapsed.has(title) ? collapsed.delete(title) : collapsed.add(title); render(); } }, `${open ? '▾' : '▸'} ${title}`),
    open ? el('div', {}, ...rows) : null,
  );
}

function render(): void {
  root.replaceChildren();
  if (!connected) {
    root.append(el('p', { className: 'empty' }, 'No design session.'), el('button', { onclick: () => send({ type: 'command', command: 'flutterDesigner.startDesignSession' }) }, 'Start Design Session'));
    return;
  }
  if (!state) {
    root.append(el('p', { className: 'empty' }, 'Select a widget in the app (DESIGN mode) or in the Widget Tree.'));
    return;
  }
  const node = state.node;
  const d = state.description;
  const header = el(
    'header',
    {},
    el('div', { className: 'title' }, d?.node.displayName ?? node.type, busy ? el('span', { className: 'busy' }, ' ⟳') : null),
    el('div', { className: 'meta' },
      el('a', { href: '#', onclick: (e: Event) => { e.preventDefault(); send({ type: 'openSource' }); } }, `${state.path.split(/[\\/]/).pop()}:${node.location?.line}`),
      d?.node.kind && d.node.kind !== 'static' ? el('span', { className: `badge ${d.node.kind}` }, d.node.kind) : null,
      node.instances > 1 ? el('span', { className: 'badge generated' }, `${node.instances} instances`) : null,
      d?.node.isConst ? el('span', { className: 'badge' }, 'const') : null,
    ),
    node.ancestors?.length
      ? el('div', { className: 'crumbs' }, [...node.ancestors].slice(0, 4).reverse().map((a: Json) => a.type).concat(node.type).join(' › '))
      : null,
  );
  root.append(header);
  if (state.error) root.append(el('div', { className: 'error' }, state.error));
  if (!d) return;
  for (const limitation of d.limitations ?? []) root.append(el('div', { className: 'warning' }, limitation));
  if (d.node.documentation) root.append(el('div', { className: 'doc' }, d.node.documentation));

  root.append(
    el('input', {
      type: 'search',
      className: 'search',
      placeholder: 'Search properties…',
      value: filter,
      oninput: (e: Event) => {
        filter = (e.target as HTMLInputElement).value.toLowerCase();
        const pos = (e.target as HTMLInputElement).selectionStart;
        render();
        const search = root.querySelector<HTMLInputElement>('input.search');
        search?.focus();
        if (pos !== null) search?.setSelectionRange(pos, pos);
      },
    }),
  );
  const match = (p: Json) => !filter || p.name.toLowerCase().includes(filter) || String(p.category).toLowerCase().includes(filter);
  const byCategory = new Map<string, Json[]>();
  for (const p of d.properties as Json[]) {
    if (!match(p)) continue;
    const list = byCategory.get(p.category) ?? [];
    list.push(p);
    byCategory.set(p.category, list);
  }
  for (const category of d.categories as string[]) {
    const props = (byCategory.get(category) ?? []).sort((a, b) => Number(b.hasArgument) - Number(a.hasArgument));
    const s = section(category, props.map(propertyRow));
    if (s) root.append(s);
  }
  const events = (d.events as Json[]).filter(match);
  const ev = section('Events', events.map(eventRow));
  if (ev) root.append(ev);
  const slots = section('Children', (d.slots as Json[]).map(slotRow));
  if (slots) root.append(slots);
  const layoutRows = [
    node.size ? ['size', `${node.size[0].toFixed(1)} × ${node.size[1].toFixed(1)}`] : null,
    node.constraints ? ['constraints', node.constraints] : null,
    node.renderObject ? ['render object', node.renderObject] : null,
  ].filter(Boolean) as string[][];
  const layout = section('Layout (runtime)', layoutRows.map(([k, v]) => el('div', { className: 'row info' }, el('label', {}, k), el('div', { className: 'editor muted' }, v))));
  if (layout) root.append(layout);
}

window.addEventListener('message', (event: MessageEvent) => {
  const message = event.data as Json;
  switch (message.type) {
    case 'selection':
      if (message.connected !== undefined) connected = message.connected;
      if (message.state !== undefined) {
        const changedNode = state?.node?.id !== message.state?.node?.id;
        state = message.state;
        if (changedNode) fxMode.clear();
        else for (const key of [...fxMode]) if (key.startsWith('literal:')) fxMode.delete(key);
      }
      render();
      break;
    case 'busy':
      busy = message.value;
      render();
      break;
    case 'focusPrimary':
      root.querySelector<HTMLElement>('.row.set input, .row input')?.focus();
      break;
  }
});

send({ type: 'ready' });
