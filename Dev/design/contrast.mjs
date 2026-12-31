// How well the shared colors can be read (WCAG 2 contrast ratios), worked out from the values in LiveView/Shared/td.css.
//   node Dev/design/contrast.mjs            the whole table, dark and light. Exit code 1 when a pair is under what it needs
//   node Dev/design/contrast.mjs --json     the same for the tests
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
const hex = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16));
const lum = c => { const [r, g, b] = c.map(v => { v /= 255; return v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
export const mix = (a, b, t) => '#' + hex(a).map((v, i) => Math.round(v * t + hex(b)[i] * (1 - t)).toString(16).padStart(2, '0')).join('');          // a over b, t of 1 is all a
export const ratio = (a, b) => { const x = lum(hex(a)), y = lum(hex(b)); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
export function tokens() {
  const css = readFileSync(new URL('../../LiveView/Shared/td.css', import.meta.url), 'utf8'), out = { light: {}, dark: {} };
  for (const m of css.matchAll(/--([\w-]+):light-dark\((#[0-9a-f]{6}),(#[0-9a-f]{6})\)/g)) { out.light[m[1]] = m[2]; out.dark[m[1]] = m[3]; }
  for (const m of css.matchAll(/--(sheet|sheet-top):light-dark\((#[0-9a-f]{8}),(#[0-9a-f]{8})\)/g)) { out.light[m[1]] = m[2]; out.dark[m[1]] = m[3]; }
  out.tint = Number(/\.pill\{[^}]*var\(--c\) (\d+)%/.exec(css)[1]) / 100; return out;
}
// The sheet of glass over a color behind it. The worst of the lights behind the page counts, so text can be read wherever it stands.
const over = (sheet, back) => mix(sheet.slice(0, 7), back, parseInt(sheet.slice(7), 16) / 255);
export function pairs() {
  const all = tokens(), out = [];
  for (const name of ['light', 'dark']) {
    const t = all[name], add = (what, a, b, needs) => out.push({ look: name, what, ratio: Math.round(100 * ratio(a, b)) / 100, needs });
    for (const k of ['ink', 'soft', 'faint', 'accent', 'ok', 'warn', 'bad', 'info', 'idle']) for (const on of ['card', 'bg', 'raise']) if (!(k === 'idle' && on === 'raise')) add(`${k} on ${on}`, t[k], t[on], 4.5);
    const worst = (color, sheet) => ['bg', 'glow1', 'glow2', 'glow3'].map(g => over(t[sheet], t[g])).sort((a, b) => ratio(color, a) - ratio(color, b))[0], on = (what, k, sheet, needs) => add(what, t[k], worst(t[k], sheet), needs);
    for (const k of ['ink', 'soft', 'faint', 'accent', 'ok', 'warn', 'bad', 'info', 'idle']) on(`${k} on the glass`, k, 'sheet', 4.5);
    on('field border on the glass', 'field', 'sheet', 3); on('ink on the header', 'ink', 'sheet-top', 4.5); on('soft on the header', 'soft', 'sheet-top', 4.5);
    for (const k of ['accent', 'ok', 'warn', 'bad', 'idle']) { add(`${k} on its pill`, t[k], mix(t[k], t.card, all.tint), 4.5); add(`ink on a note in ${k}`, t.ink, mix(t[k], t.card, .1), 4.5); }
    add('text on the main button', t['on-accent'], t.accent, 4.5);
    for (const on of ['card', 'bg']) add(`field border on ${on}`, t.field, t[on], 3);
    for (const k of ['accent', 'ok', 'warn', 'bad', 'info', 'idle']) add(`${k} bar on its track`, t[k], t.track, 3);
    add('focus ring on bg', t.accent, t.bg, 3); add('knob of a switch that is off', t.card, t.field, 3);
  }
  return out;
}
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const list = pairs(), bad = list.filter(p => p.ratio < p.needs);
  if (process.argv.includes('--json')) console.log(JSON.stringify(list));
  else { for (const p of list) console.log(`${p.look.padEnd(6)}${p.what.padEnd(34)}${p.ratio.toFixed(2).padStart(6)}  needs ${p.needs}${p.ratio < p.needs ? '   TOO LOW' : ''}`); console.log(bad.length ? `${bad.length} too low` : `All ${list.length} are fine`); process.exitCode = bad.length ? 1 : 0; }
}
