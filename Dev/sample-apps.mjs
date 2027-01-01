// Made-up apps of a made-up Intune, for the Configurator on the pretend server. The checks are what Touchdown.Apps.ps1 makes of such rules.
import { deflateSync } from 'node:zlib';
const id = n => `a0000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
// A small real PNG: one color with a white shape on it.
function png([r, g, b], white) {
  const raw = Buffer.alloc(56 * (56 * 3 + 1)); for (let y = 0; y < 56; y++) for (let x = 0; x < 56; x++) raw.set(white(x, y) ? [255, 255, 255] : [r, g, b], y * 169 + 1 + x * 3);
  const table = Array.from({ length: 256 }, (_, n) => { for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1; return n >>> 0; }), crc = d => { let c = ~0; for (const v of d) c = table[(c ^ v) & 255] ^ (c >>> 8); return ~c >>> 0; };
  const part = (t, d) => { const a = Buffer.concat([Buffer.from(t), d]), o = Buffer.alloc(a.length + 8); o.writeUInt32BE(d.length); a.copy(o, 4); o.writeUInt32BE(crc(a), a.length + 4); return o; }, head = Buffer.alloc(13); head.writeUInt32BE(56); head.writeUInt32BE(56, 4); head.set([8, 2, 0, 0, 0], 8);
  return 'data:image/png;base64,' + Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), part('IHDR', head), part('IDAT', deflateSync(raw)), part('IEND', Buffer.alloc(0))]).toString('base64');
}
const round = (x, y) => (x - 28) ** 2 + (y - 28) ** 2 < 196, door = (x, y) => x > 15 && x < 41 && y > 27 && y < 43 || (x - 28) ** 2 + (y - 28) ** 2 < 169 && y < 29, sheet = (x, y) => x > 16 && x < 40 && y > 11 && y < 45, four = (x, y) => x > 10 && x < 46 && y > 10 && y < 46 && Math.abs(x - 28) > 2 && Math.abs(y - 28) > 2;
const ready = (check, more) => ({ need: 'ready', why: '', check, late: false, choices: [], kind: 'app', ...more }), type = (why, kind = 'app') => ({ need: 'fill', why, check: null, late: false, choices: [], kind });
const store = 'Intune does not say how to find a Store app on the computer.', file = { type: 'file', path: '%ProgramFiles%\\Litware\\codecs.dll' }, code = '{7C1E0A52-3B4D-4F6A-9D21-5E8F0B6A1C34}';
// name, publisher, kind, assigned, picture, what it fills in, required
const MADE = [
  ['Contoso Time Sheet', 'Contoso IT', 'appx', true, png([91, 74, 138], round), ready({ type: 'appx', name: 'Contoso.TimeSheet' }, { kind: 'appx' }), true],
  ['Contoso VPN', 'Contoso IT', 'win32', true, png([31, 95, 139], door), ready({ type: 'file', path: '%ProgramFiles%\\Contoso\\VPN\\vpn.exe', minVersion: '4.2' }), true],
  ['Fabrikam Reader', 'Fabrikam', 'win32', true, png([155, 58, 47], sheet), ready({ type: 'msi', code }), true],
  ['Litware Codecs', 'Litware', 'win32', false, '', { ...type('Intune checks 3 things and wants all of them. Touchdown can check only one. 1 of them cannot be used here.'), need: 'choose', choices: [{ check: file, why: '', late: false }, { check: { type: 'registry', path: 'HKLM:\\SOFTWARE\\Litware', name: 'Installed', equals: '1' }, why: '', late: true }] }, false],
  ['Microsoft 365 Apps', 'Microsoft', 'office', true, png([165, 72, 31], four), { ...ready({ type: 'app', name: 'Microsoft 365 Apps*' }), need: 'confirm', why: 'Intune does not say how it checks Microsoft 365 Apps. This is the check Touchdown itself uses for it.' }, true],
  ['Northwind Notes', 'Northwind Traders', 'store', true, png([122, 90, 18], sheet), type(store, 'appx'), false],
  ['Proseware Ledger', 'Proseware', 'msi', true, '', { ...ready({ type: 'msi', code: code.replace('7C', '8D'), minVersion: '11.3' }), need: 'confirm', why: 'Intune wants exactly version 11.3. Touchdown can only look for 11.3 or newer.' }, true],
  ['Tailspin Print', 'Tailspin Toys', 'win32', true, png([63, 107, 69], (x, y) => x > 12 && x < 44 && y > 22 && y < 40 || x > 18 && x < 38 && y > 11 && y < 20), type('Intune checks this app with a script, and Touchdown cannot use that.'), true],
  ['Wingtip <b>Fonts</b>', 'Wingtip', 'win32', false, '', type('Intune looks at the date of a file, and Touchdown cannot do that.'), false],
  ['Woodgrove Studio', 'Woodgrove', 'win32', true, '', { ...ready({ type: 'registry', path: 'HKLM:\\SOFTWARE\\Woodgrove', name: 'Serial', equals: 'MADE-UP00-KEY0-0000' }, { late: true }), need: 'confirm', why: 'This value looks like a license key. It would be in your checklist, and every new computer gets it.' }, true],
];
// how: normal, none, many, permission, busy, reading, down, slow, lost (the list works, and then Intune stops)
export async function appsAnswer(how, body) {
  const all = how === 'none' ? [] : how === 'many' ? [...MADE, ...Array.from({ length: 180 }, (_, i) => [`Made-up app ${String(i + 1).padStart(3, '0')}`, 'Contoso IT', 'win32', i % 3 > 0, '', type('Intune checks this app with a script, and Touchdown cannot use that.'), false])] : MADE, at = x => all[all.findIndex((_, i) => id(i + 1) === x)];
  if (how === 'slow') await new Promise(r => setTimeout(r, 4000));
  if (['permission', 'down'].includes(how)) return { state: how }; if (how === 'busy') return { state: 'busy', seconds: 45 }; if (how === 'reading') return { state: 'busy', seconds: 10, reading: true };
  if (body.icons) return { state: 'ok', icons: Object.fromEntries(body.icons.filter(at).map(x => [x, at(x)[4]])) };
  if (body.id) return how === 'lost' ? { state: 'down' } : at(body.id) ? { state: 'ok', app: { ...at(body.id)[5], required: at(body.id)[6] } } : { state: 'gone' };
  return { state: 'ok', apps: all.map(([name, publisher, type, assigned], i) => ({ id: id(i + 1), name, publisher, type, assigned })), whole: how !== 'many', seconds: 0 };
}
