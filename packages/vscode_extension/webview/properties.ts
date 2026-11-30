/* Property editor webview (browser context, no imports). */

interface VsCodeApi {
  postMessage(message: unknown): void;
}
declare function acquireVsCodeApi(): VsCodeApi;

type Json = Record<string, any>;

const vscode = acquireVsCodeApi();
const root = document.getElementById('root')!;
const picker = document.getElementById('picker')!;
let state: Json | null = null;
let connected = false;
let busy = false;
let filter = '';
let preview: { id: string; png: string | null } | null = null;
let assets: { path: string; uri: string | null }[] | null = null;
const iconCache = new Map<string, { icons: Json[]; fontUri: string | null }>();
const collapsed = new Set<string>(['Advanced']);
const expanded = new Set<string>();
const fxMode = new Set<string>();

function el<K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Json = {}, ...children: (Node | string | null | undefined | false)[]): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on') && typeof value === 'function') node.addEventListener(key.substring(2), value as EventListener);
    else if (key === 'className') node.className = value;
    else if (key === 'value') (node as HTMLInputElement).value = String(value);
    else if (key === 'checked') (node as HTMLInputElement).checked = !!value;
    else node.setAttribute(key, value === true ? '' : String(value));
  }
  for (const child of children) if (child !== null && child !== undefined && child !== false) node.append(child);
  return node;
}

function send(message: Json): void {
  vscode.postMessage(message);
}

/** Editing context of a property: its path inside composite values. */
interface Ctx {
  path: string[];
}

function keyOf(ctx: Ctx, name: string): string {
  return [...ctx.path, name].join('.');
}

function setProperty(ctx: Ctx, name: string, value: Json, overwriteExpression = false): void {
  send({ type: 'setProperty', name, path: ctx.path, value, overwriteExpression });
}

function removeProperty(ctx: Ctx, name: string): void {
  send({ type: 'removeProperty', name, path: ctx.path });
}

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

const overwrite = (p: Json) => p.value?.kind === 'expression';

// ---------------------------------------------------------------------------
// Editors (one function per editor kind: open for extension)
// ---------------------------------------------------------------------------

type Editor = (p: Json, ctx: Ctx) => HTMLElement;

function numberInput(p: Json, ctx: Ctx, value: unknown, onValue: (n: number) => void, opts: Json = {}): HTMLInputElement {
  return el('input', {
    type: 'number',
    step: opts.step ?? '1',
    min: opts.min,
    value: value ?? '',
    placeholder: opts.placeholder ?? '',
    title: opts.title,
    oninput: (e: Event) => {
      const raw = (e.target as HTMLInputElement).value;
      if (raw === '' || !Number.isFinite(Number(raw))) return;
      debounced(keyOf(ctx, p.name) + (opts.title ?? ''), () => onValue(Number(raw)));
    },
  });
}

const editors: Record<string, Editor> = {
  bool: (p, ctx) =>
    el('input', {
      type: 'checkbox',
      checked: p.value?.kind === 'literal' ? p.value.value : p.defaultValue === 'true',
      onchange: (e: Event) => setProperty(ctx, p.name, { kind: 'literal', value: (e.target as HTMLInputElement).checked }, overwrite(p)),
    }),
  int: (p, ctx) => numberInput(p, ctx, p.value?.kind === 'literal' ? p.value.value : '', (n) => setProperty(ctx, p.name, { kind: 'literal', value: n }, overwrite(p)), { placeholder: p.defaultValue }),
  double: (p, ctx) =>
    numberInput(p, ctx, p.value?.kind === 'literal' ? p.value.value : '', (n) => setProperty(ctx, p.name, { kind: 'literal', value: n }, overwrite(p)), {
      step: '0.5',
      placeholder: p.value?.value === 'infinity' ? '∞' : p.defaultValue,
    }),
  string: (p, ctx) =>
    el('input', {
      type: 'text',
      value: p.value?.kind === 'literal' ? p.value.value : '',
      placeholder: p.defaultValue ?? '',
      onchange: (e: Event) => setProperty(ctx, p.name, { kind: 'literal', value: (e.target as HTMLInputElement).value }, overwrite(p)),
    }),
  enum: (p, ctx) => selectEditor(p, ctx, p.hints?.values ?? [], 'enum'),
  preset: (p, ctx) => (p.hints?.className === 'Alignment' ? alignmentEditor(p, ctx) : selectEditor(p, ctx, p.hints?.values ?? [], 'preset')),
  color: (p, ctx) => {
    const v = p.value ?? {};
    const argb: number | undefined = v.argb;
    return el(
      'span',
      { className: 'color' },
      el('input', {
        type: 'color',
        value: argb !== undefined ? argbToHex(argb) : '#000000',
        onchange: (e: Event) => setProperty(ctx, p.name, { kind: 'color', argb: hexToArgb((e.target as HTMLInputElement).value, argb !== undefined ? argb >>> 24 : 0xff) }, overwrite(p)),
      }),
      el('input', {
        type: 'text',
        className: 'hex',
        value: argb !== undefined ? `0x${(argb >>> 0).toString(16).toUpperCase().padStart(8, '0')}` : '',
        placeholder: '0xAARRGGBB',
        title: v.kind === 'colorRef' ? v.ref : 'ARGB',
        onchange: (e: Event) => {
          const n = Number((e.target as HTMLInputElement).value.trim().replace(/^#/, '0xFF'));
          if (Number.isFinite(n)) setProperty(ctx, p.name, { kind: 'color', argb: n }, overwrite(p));
        },
      }),
      v.kind === 'colorRef' ? el('span', { className: 'muted' }, v.ref) : null,
    );
  },
  edgeInsets: (p, ctx) => sidesEditor(p, ctx, ['left', 'top', 'right', 'bottom'], 'edgeInsets', ['L', 'T', 'R', 'B']),
  borderRadius: (p, ctx) => sidesEditor(p, ctx, ['topLeft', 'topRight', 'bottomLeft', 'bottomRight'], 'borderRadius', ['↖', '↗', '↙', '↘']),
  boxConstraints: (p, ctx) => {
    const v = p.value?.kind === 'boxConstraints' ? p.value : {};
    const fields = ['minWidth', 'maxWidth', 'minHeight', 'maxHeight'];
    const inputs = fields.map((f) =>
      el('input', { type: 'number', min: '0', value: v[f] ?? '', placeholder: f.startsWith('max') ? '∞' : '0', title: f }),
    );
    const commit = () => {
      const value: Json = { kind: 'boxConstraints' };
      fields.forEach((f, i) => (value[f] = inputs[i].value === '' ? null : Number(inputs[i].value)));
      setProperty(ctx, p.name, value, overwrite(p));
    };
    inputs.forEach((i) => i.addEventListener('change', commit));
    return el('span', { className: 'grid2' }, ...fields.map((f, i) => el('label', {}, f.replace('Width', ' W').replace('Height', ' H'), inputs[i])));
  },
  duration: (p, ctx) =>
    numberInput(p, ctx, p.value?.kind === 'duration' ? p.value.milliseconds : '', (n) => setProperty(ctx, p.name, { kind: 'duration', milliseconds: n }, overwrite(p)), {
      step: '50',
      min: '0',
      placeholder: 'ms',
    }),
  icon: (p, ctx) => {
    const current = p.value?.kind === 'preset' ? `${p.value.className}.${p.value.value}` : '';
    return el(
      'span',
      { className: 'icon-editor' },
      p.value?.kind === 'preset' ? glyph(p.value.className, p.value.value) : null,
      el('input', {
        type: 'text',
        value: current,
        placeholder: 'Icons.settings',
        onchange: (e: Event) => {
          const [className, name] = (e.target as HTMLInputElement).value.trim().split('.');
          if (className && name) setProperty(ctx, p.name, { kind: 'preset', className, value: name }, overwrite(p));
        },
      }),
      el('button', { className: 'icon', title: 'Browse icons', onclick: () => openIconPicker(p, ctx) }, '⌕'),
    );
  },
  asset: (p, ctx) => {
    const current = p.value?.kind === 'literal' ? p.value.value : '';
    const select = el(
      'select',
      { onchange: (e: Event) => setProperty(ctx, p.name, { kind: 'literal', value: (e.target as HTMLSelectElement).value }, overwrite(p)) },
      el('option', { value: '' }, assets ? '(choose asset)' : 'loading…'),
      ...(assets ?? []).map((a) => el('option', { value: a.path, selected: a.path === current }, a.path)),
    );
    if (!assets) send({ type: 'requestAssets' });
    const thumb = (assets ?? []).find((a) => a.path === current)?.uri;
    return el('span', { className: 'asset' }, thumb ? el('img', { src: thumb, className: 'thumb', alt: current }) : null, select);
  },
};

function sidesEditor(p: Json, ctx: Ctx, sides: string[], kind: string, labels: string[]): HTMLElement {
  const v = p.value?.kind === kind ? p.value : Object.fromEntries(sides.map((s) => [s, 0]));
  const inputs = sides.map((side, i) => el('input', { type: 'number', min: '0', step: '1', value: v[side], title: side, 'aria-label': labels[i] }));
  const all = el('input', { type: 'number', min: '0', step: '1', value: sides.every((s) => v[s] === v[sides[0]]) ? v[sides[0]] : '', title: 'all' });
  const commit = (useAll: boolean) => {
    const value: Json = { kind, mode: useAll ? 'all' : 'auto' };
    sides.forEach((s, i) => (value[s] = Number(useAll ? all.value : inputs[i].value) || 0));
    setProperty(ctx, p.name, value, overwrite(p));
  };
  all.addEventListener('change', () => commit(true));
  inputs.forEach((i) => i.addEventListener('change', () => commit(false)));
  return el(
    'span',
    { className: 'sides' },
    el('label', {}, 'all ', all),
    el('span', { className: 'ltrb' }, ...inputs.map((input, i) => el('label', { title: sides[i] }, labels[i], input))),
  );
}

function selectEditor(p: Json, ctx: Ctx, values: string[], kind: string): HTMLElement {
  const current = p.value?.kind === kind ? p.value.value : '';
  const select = el(
    'select',
    {
      onchange: (e: Event) => {
        const value = (e.target as HTMLSelectElement).value;
        if (value === '') removeProperty(ctx, p.name);
        else setProperty(ctx, p.name, { kind, value, className: p.hints?.className }, overwrite(p));
      },
    },
    el('option', { value: '' }, p.hasArgument ? '(remove → default)' : `(default${p.defaultValue ? `: ${p.defaultValue}` : ''})`),
    ...values.map((v) => el('option', { value: v, selected: v === current }, v)),
  );
  (select as HTMLSelectElement).value = current;
  return select;
}

const ALIGNMENT_GRID = ['topLeft', 'topCenter', 'topRight', 'centerLeft', 'center', 'centerRight', 'bottomLeft', 'bottomCenter', 'bottomRight'];

function alignmentEditor(p: Json, ctx: Ctx): HTMLElement {
  const current = p.value?.kind === 'preset' ? p.value.value : null;
  return el(
    'span',
    { className: 'align-grid', title: current ?? p.defaultValue ?? 'default' },
    ...ALIGNMENT_GRID.map((name) =>
      el('button', {
        className: `cell ${name === current ? 'on' : ''}`,
        title: `Alignment.${name}`,
        onclick: () => setProperty(ctx, p.name, { kind: 'preset', className: 'Alignment', value: name }, overwrite(p)),
      }),
    ),
  );
}

function expressionEditor(p: Json, ctx: Ctx): HTMLElement {
  return el('input', {
    type: 'text',
    className: 'code',
    value: p.value?.source ?? '',
    placeholder: 'Dart expression',
    spellcheck: 'false',
    onchange: (e: Event) => setProperty(ctx, p.name, { kind: 'expression', source: (e.target as HTMLInputElement).value }),
  });
}

// ---------------------------------------------------------------------------
// Icon picker (real glyphs from the Material Icons font)
// ---------------------------------------------------------------------------

const loadedFonts = new Set<string>();

function ensureFont(className: string, uri: string | null): void {
  if (!uri || loadedFonts.has(className)) return;
  loadedFonts.add(className);
  const face = new FontFace(`fd-${className}`, `url(${uri})`);
  face.load().then((f) => {
    (document as any).fonts.add(f);
    render();
  });
}

function glyph(className: string, name: string): HTMLElement | null {
  const data = iconCache.get(className);
  const icon = data?.icons.find((i) => i.name === name);
  if (!icon || !data?.fontUri) return null;
  const span = el('span', { className: `glyph glyph-${className}`, title: `${className}.${name}` }, String.fromCodePoint(icon.codePoint));
  return span;
}

let pickerTarget: { p: Json; ctx: Ctx } | null = null;
let pickerQuery = '';
let pickerClass = 'Icons';

function openIconPicker(p: Json, ctx: Ctx): void {
  pickerTarget = { p, ctx };
  pickerQuery = '';
  const className = p.value?.kind === 'preset' ? p.value.className : 'Icons';
  pickerClass = className;
  if (!iconCache.has(className)) send({ type: 'requestIcons', className });
  renderPicker(className);
}

function renderPicker(className: string): void {
  if (!pickerTarget) {
    picker.hidden = true;
    return;
  }
  picker.hidden = false;
  const data = iconCache.get(className);
  const close = () => {
    pickerTarget = null;
    picker.hidden = true;
  };
  const search = el('input', {
    type: 'search',
    placeholder: `Search ${className}…`,
    value: pickerQuery,
    oninput: (e: Event) => {
      pickerQuery = (e.target as HTMLInputElement).value.toLowerCase();
      renderPicker(className);
      const s = picker.querySelector<HTMLInputElement>('input[type=search]');
      s?.focus();
      s?.setSelectionRange(pickerQuery.length, pickerQuery.length);
    },
  });
  const matches = (data?.icons ?? []).filter((i) => !pickerQuery || String(i.name).toLowerCase().includes(pickerQuery)).slice(0, 240);
  picker.replaceChildren(
    el(
      'div',
      { className: 'picker-head' },
      ...['Icons', 'CupertinoIcons'].map((name) =>
        el(
          'button',
          {
            className: `tab ${name === className ? 'on' : ''}`,
            onclick: () => {
              if (!iconCache.has(name)) send({ type: 'requestIcons', className: name });
              pickerClass = name;
              renderPicker(name);
            },
          },
          name,
        ),
      ),
      search,
      el('button', { className: 'icon', onclick: close }, '✕'),
    ),
    data
      ? el(
          'div',
          { className: 'picker-grid' },
          ...matches.map((icon) =>
            el(
              'button',
              {
                className: 'picker-cell',
                title: `${className}.${icon.name}`,
                onclick: () => {
                  const { p, ctx } = pickerTarget!;
                  setProperty(ctx, p.name, { kind: 'preset', className, value: icon.name }, overwrite(p));
                  close();
                },
              },
              data.fontUri ? el('span', { className: `glyph glyph-${className}` }, String.fromCodePoint(icon.codePoint)) : null,
              el('span', { className: 'picker-name' }, icon.name),
            ),
          ),
        )
      : el('p', { className: 'muted' }, 'Loading icons…'),
  );
}

// ---------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------

function objectRow(p: Json, ctx: Ctx): HTMLElement {
  const key = keyOf(ctx, p.name);
  const open = expanded.has(key) || filter !== '';
  const children: Json[] = p.properties ?? [];
  const childCtx: Ctx = { path: [...ctx.path, p.name] };
  const setCount = children.filter((c) => c.hasArgument).length;
  return el(
    'div',
    { className: 'object' },
    el(
      'div',
      { className: 'row object-head' },
      el(
        'label',
        { className: p.hasArgument ? 'set' : '', title: `${p.type}${p.documentation ? `\n\n${p.documentation}` : ''}`, onclick: () => { open ? expanded.delete(key) : expanded.add(key); render(); } },
        `${open ? '▾' : '▸'} ${p.name}`,
      ),
      el(
        'div',
        { className: 'editor muted' },
        p.objectType,
        p.viaCopyWith ? el('span', { className: 'badge', title: `Edited with .copyWith() on ${p.value?.source ?? 'the expression'}` }, 'copyWith') : null,
        setCount ? el('span', { className: 'muted small' }, ` · ${setCount} set`) : null,
      ),
      p.hasArgument && !p.required ? el('button', { className: 'icon', title: 'Remove (use default)', onclick: () => removeProperty(ctx, p.name) }, '↺') : null,
    ),
    open ? el('div', { className: 'object-body' }, ...children.map((c) => propertyRow(c, childCtx))) : null,
  );
}

function propertyRow(p: Json, ctx: Ctx = { path: [] }): HTMLElement {
  if (p.editor === 'object' && p.value?.kind !== 'expression') return objectRow(p, ctx);
  if (p.editor === 'object' && p.viaCopyWith) return objectRow(p, ctx);
  const key = keyOf(ctx, p.name);
  const isExpression = overwrite(p);
  const literal: Editor | undefined = editors[p.editor];
  const useFx = (isExpression && !fxMode.has(`literal:${key}`)) || fxMode.has(key) || !literal;
  const editor = useFx ? expressionEditor(p, ctx) : literal(fxMode.has(`literal:${key}`) ? { ...p, value: undefined } : p, ctx);
  const fxToggle = literal !== undefined
    ? el(
        'button',
        {
          className: `fx ${useFx ? 'on' : ''}`,
          title: isExpression
            ? 'Dart expression. Click for a literal editor (the expression is replaced only when you change the value).'
            : 'Edit as Dart expression',
          onclick: () => {
            if (useFx && isExpression) fxMode.add(`literal:${key}`);
            else if (useFx) fxMode.delete(key);
            else if (fxMode.has(`literal:${key}`)) fxMode.delete(`literal:${key}`);
            else fxMode.add(key);
            render();
          },
        },
        'fx',
      )
    : null;
  const reset = p.hasArgument && !p.required ? el('button', { className: 'icon', title: 'Remove argument (use default)', onclick: () => removeProperty(ctx, p.name) }, '↺') : null;
  const bound = isExpression && p.value?.binding === true;
  const bind = el(
    'button',
    {
      className: `icon bind ${bound ? 'on' : ''}`,
      title: bound ? `Bound to ${p.value.source}. Click to bind to another value.` : 'Bind to a value (state, widget field, provider…)',
      onclick: () => send({ type: 'bind', name: p.name, path: ctx.path }),
    },
    '🔗',
  );
  const label = el('label', { className: p.hasArgument ? 'set' : '', title: `${p.type}${p.documentation ? `\n\n${p.documentation}` : ''}` }, p.name, p.required ? el('span', { className: 'req' }, '*') : null);
  const warn = fxMode.has(`literal:${key}`);
  return el(
    'div',
    { className: `row ${bound ? 'bound' : ''}`, 'data-name': key },
    label,
    el('div', { className: `editor ${warn ? 'warn' : ''}`, title: warn ? `Replaces ${p.value?.source}` : null }, editor),
    fxToggle,
    bind,
    reset,
  );
}

function eventRow(e: Json): HTMLElement {
  const v = e.value ?? { kind: 'null' };
  const summary = v.kind === 'methodRef' ? `${v.method}()` : v.kind === 'closure' ? (v.empty ? '() { }' : 'closure { … }') : v.kind === 'null' ? '—' : v.source;
  return el(
    'div',
    { className: 'row event', 'data-name': e.name },
    el('label', { title: `${e.type}${e.documentation ? `\n\n${e.documentation}` : ''}` }, e.name),
    el(
      'div',
      { className: 'editor' },
      el('input', {
        type: 'text',
        className: 'code',
        value: v.kind === 'null' ? '' : v.source,
        placeholder: 'method name or closure',
        title: summary,
        spellcheck: 'false',
        onchange: (ev: Event) => {
          const source = (ev.target as HTMLInputElement).value.trim();
          if (source) setProperty({ path: [] }, e.name, { kind: 'expression', source });
          else removeProperty({ path: [] }, e.name);
        },
      }),
    ),
    v.kind === 'methodRef' || v.kind === 'closure'
      ? el('button', { className: 'icon', title: v.kind === 'methodRef' ? `Go to ${v.method}` : 'Go to closure', onclick: () => send({ type: 'goToHandler', event: e.name, offset: v.offset }) }, '↗')
      : null,
    el('button', { className: 'icon', title: 'Choose an action (navigate, dialog, setState, provider, bloc…)', onclick: () => send({ type: 'eventAction', event: e.name }) }, '⚡'),
    v.kind === 'null' || v.kind === 'closure'
      ? el(
          'button',
          { className: 'icon', title: v.kind === 'closure' ? 'Extract closure into a method' : 'Create handler method', onclick: () => send({ type: 'createHandler', event: e.name }) },
          v.kind === 'closure' ? '⇥' : '＋',
        )
      : null,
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

function matchesFilter(p: Json): boolean {
  if (!filter) return true;
  if (p.name.toLowerCase().includes(filter) || String(p.category).toLowerCase().includes(filter)) return true;
  return (p.properties ?? []).some(matchesFilter);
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
  const shot = preview;
  root.append(
    el(
      'header',
      {},
      el('div', { className: 'title' }, d?.node.displayName ?? node.type, busy ? el('span', { className: 'busy' }, ' ⟳') : null),
      el('div', { className: 'meta' },
        el('a', { href: '#', onclick: (e: Event) => { e.preventDefault(); send({ type: 'openSource' }); } }, `${state.path.split(/[\\/]/).pop()}:${node.location?.line}`),
        d?.node.kind && d.node.kind !== 'static' ? el('span', { className: `badge ${d.node.kind}` }, d.node.kind) : null,
        node.instances > 1 ? el('span', { className: 'badge generated' }, `${node.instances} instances`) : null,
        d?.node.isConst ? el('span', { className: 'badge' }, 'const') : null,
        node.size ? el('span', { className: 'muted small' }, `${Math.round(node.size[0])} × ${Math.round(node.size[1])}`) : null,
        d?.node.conversions?.length ? el('button', { className: 'icon', title: `Convert to ${d.node.conversions.join(', ')}`, onclick: () => send({ type: 'convert' }) }, '⇄') : null,
      ),
      node.ancestors?.length ? el('div', { className: 'crumbs' }, [...node.ancestors].slice(0, 4).reverse().map((a: Json) => a.type).concat(node.type).join(' › ')) : null,
      shot && shot.id === node.id && shot.png ? el('div', { className: 'preview' }, el('img', { src: `data:image/png;base64,${shot.png}`, alt: `${node.type} preview` })) : null,
    ),
  );
  if (state.error) root.append(el('div', { className: 'error' }, state.error));
  if (!d) return;
  const common: Set<string> | null = state.additional?.length ? new Set(state.common ?? []) : null;
  if (common) {
    root.append(
      el('div', { className: 'warning' }, `${state.additional.length + 1} widgets selected — editing applies to all (only shared properties are shown).`),
    );
  }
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
  const byCategory = new Map<string, Json[]>();
  for (const p of d.properties as Json[]) {
    if (!matchesFilter(p)) continue;
    if (common && !common.has(p.name)) continue;
    const list = byCategory.get(p.category) ?? [];
    list.push(p);
    byCategory.set(p.category, list);
  }
  for (const category of d.categories as string[]) {
    const props = (byCategory.get(category) ?? []).sort((a, b) => Number(b.hasArgument) - Number(a.hasArgument));
    const s = section(category, props.map((p) => propertyRow(p)));
    if (s) root.append(s);
  }
  const ev = section('Events', (d.events as Json[]).filter(matchesFilter).map(eventRow));
  if (ev) root.append(ev);
  const slots = section('Children', (d.slots as Json[]).map(slotRow));
  if (slots) root.append(slots);
  const layoutRows = [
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
        if (changedNode) {
          fxMode.clear();
          preview = null;
        } else for (const key of [...fxMode]) if (key.startsWith('literal:')) fxMode.delete(key);
      }
      render();
      break;
    case 'busy':
      busy = message.value;
      render();
      break;
    case 'preview':
      preview = { id: message.id, png: message.png };
      render();
      break;
    case 'icons':
      iconCache.set(message.className, { icons: message.icons, fontUri: message.fontUri });
      ensureFont(message.className, message.fontUri);
      if (pickerTarget) renderPicker(pickerClass);
      render();
      break;
    case 'assets':
      assets = message.assets;
      render();
      break;
    case 'focusPrimary':
      root.querySelector<HTMLElement>('.row input, .row select')?.focus();
      break;
  }
});

send({ type: 'ready' });
// Icons used by the current selection render as glyphs once the font is known.
send({ type: 'requestIcons', className: 'Icons' });
