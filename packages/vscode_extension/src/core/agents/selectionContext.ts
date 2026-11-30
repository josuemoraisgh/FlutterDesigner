import { WidgetDescription } from '../engine/codeEngine';

/**
 * Markdown describing the selected widget for an AI chat: where it is, what
 * is set, its events and its source, plus the target the designer's MCP
 * tools accept. Pure: the caller supplies paths and content.
 */
export function selectionContextMarkdown(input: {
  relativePath: string;
  line: number;
  column: number;
  widget: string;
  ancestors: string[];
  description?: WidgetDescription;
  source?: string;
  additional?: { relativePath: string; line: number; widget: string }[];
}): string {
  const d = input.description;
  const lines: string[] = [];
  lines.push(`Flutter Designer selection: \`${d?.node.displayName ?? input.widget}\` at ${input.relativePath}:${input.line}:${input.column}`);
  if (input.ancestors.length) lines.push(`Inside: ${input.ancestors.join(' › ')}`);
  if (d) {
    const set = d.properties.filter((p) => p.hasArgument).map((p) => `${p.name}: ${p.value?.source ?? '…'}`);
    if (set.length) lines.push(`Properties set: ${set.join('; ')}`);
    const events = d.events.filter((e) => e.hasArgument).map((e) => `${e.name}: ${e.value?.source ?? '…'}`);
    if (events.length) lines.push(`Events: ${events.join('; ')}`);
    const slots = d.slots.filter((s) => s.occupied).map((s) => s.name);
    if (slots.length) lines.push(`Children in: ${slots.join(', ')}`);
    for (const limitation of d.limitations ?? []) lines.push(`Note: ${limitation}`);
  }
  for (const other of input.additional ?? []) lines.push(`Also selected: \`${other.widget}\` at ${other.relativePath}:${other.line}`);
  if (input.source) lines.push('', '```dart', input.source, '```');
  lines.push(
    '',
    `Target for the Flutter Designer MCP tools (describe_widget, bindings, edit): {"file": "${input.relativePath}", "line": ${input.line}, "column": ${input.column}}`,
  );
  return lines.join('\n');
}
