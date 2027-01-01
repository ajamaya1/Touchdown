// Makes the three diagrams for Docs/IT-SECURITY-REVIEW.md. Run it after a change:  node Docs/diagrams/source/build.mjs
// Blue: your Azure. Orange: data leaves Azure. Gray: everything else. Text is 12 units or more in a picture 1000 wide, so print it in landscape.
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
const out = join(dirname(fileURLToPath(import.meta.url)), '..');
const INK = '#1f2933', SOFT = '#55616d', LINE = '#aab3bc', BLUE = '#1f5f8b', PALE = '#edf4f9', HOT = '#b4481e', WARM = '#fcf1ec';
const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const text = (x, y, s, o = {}) => `<text x="${x}" y="${y}" font-size="${o.size || 12}" fill="${o.fill || INK}"${o.bold ? ' font-weight="600"' : ''}${o.at ? ` text-anchor="${o.at}"` : ''}${o.halo ? ` paint-order="stroke" stroke="${o.halo}" stroke-width="6" stroke-linejoin="round"` : ''}>${esc(s)}</text>`;
const lines = (x, y, list, o = {}) => list.map((s, i) => text(x, y + i * (o.step || 15), s, o)).join('');
const rect = (x, y, w, h, o = {}) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${o.r ?? 3}" fill="${o.fill || '#fff'}" stroke="${o.stroke || LINE}"${o.dash ? ' stroke-dasharray="5 4"' : ''}/>`;
const path = (d, o = {}) => `<path d="${d}" fill="none" stroke="${o.color || INK}" stroke-width="1.5"${o.dash ? ' stroke-dasharray="5 4"' : ''}${o.end === false ? '' : ` marker-end="url(#${o.color === HOT ? 'hot' : 'ink'})"`}/>`;
const badge = (x, y, n, color = INK) => `<circle cx="${x}" cy="${y}" r="10" fill="${color}"/>${text(x, y + 4.2, n, { fill: '#fff', bold: true, at: 'middle' })}`;
const box = (x, y, w, h, title, list = [], o = {}) => rect(x, y, w, h, o) + text(x + 10, y + 21, title, { bold: true, size: 13 }) + lines(x + 10, y + 38, list, { fill: SOFT });
const tip = (id, c) => `<marker id="${id}" viewBox="0 0 8 8" refX="7.5" refY="4" markerWidth="8" markerHeight="8" markerUnits="userSpaceOnUse" orient="auto"><path d="M0 0L8 4L0 8z" fill="${c}"/></marker>`;
const save = (name, h, title, desc, body) => writeFileSync(join(out, name), `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1000 ${h}" width="1000" height="${h}" role="img" aria-labelledby="t d" font-family="'Segoe UI', Arial, Helvetica, sans-serif">
<title id="t">${esc(title)}</title><desc id="d">${esc(desc)}</desc>
<defs>${tip('ink', INK)}${tip('hot', HOT)}</defs>
<rect width="1000" height="${h}" fill="#fff"/>
${body.join('\n')}
</svg>
`);

// ---------------------------------------------------------------- 1. overview
{
  const b = [], up = (x, from, to, n, list, o = {}) => { b.push(path(`M${x} ${from}V${to}`, o), badge(x, (from + to) / 2, n, o.color), lines(x + 16, (from + to) / 2 - 3, list, { fill: o.color || INK })); };
  b.push(text(14, 24, 'Touchdown: who connects to whom', { bold: true, size: 16 }));
  // zones
  b.push(rect(262, 40, 372, 96, { fill: '#f5f6f7' }), text(276, 58, 'Your Microsoft 365 tenant', { bold: true, fill: SOFT }));
  b.push(rect(650, 40, 180, 96, { fill: WARM, stroke: HOT }), text(664, 58, 'Chat service', { bold: true, fill: HOT }));
  b.push(rect(262, 192, 568, 412, { fill: PALE, stroke: BLUE }), text(276, 592, 'Your Azure subscription, one resource group', { bold: true, fill: BLUE }));
  b.push(box(276, 66, 164, 58, 'Intune', ['asked through Graph']), box(456, 66, 164, 58, 'Exchange Online', ['mailbox for alerts']), box(664, 66, 152, 58, 'Teams or Slack', ['a channel you choose'], { stroke: HOT }));
  // inside Azure
  b.push(box(276, 206, 540, 56, 'Relay (Function app)', ['Checks every computer, keeps the status, sends the alerts'], { stroke: BLUE }));
  b.push(box(276, 510, 540, 56, 'Web app (Function app)', ['Live, Metrics, Configurator and Digital signage. Checks the role for every request'], { stroke: BLUE }));
  const S = [276, 386, 496, 606, 716];
  [['SignalR', ['optional']], ['Work storage', ['status of', 'setups, queues']], ['Key Vault', ['links to Teams', 'and Slack']], ['Logs', ['Log Analytics', 'workspace']], ['Records', ['policy records,', 'checklist, lists']]].forEach(([t, l], i) => b.push(box(S[i], 346, 100, 80, t, l, { stroke: BLUE, dash: !i })));
  // the computer
  b.push(box(14, 206, 136, 84, 'New computer', ['Sender: SYSTEM', 'Window: the', 'signed-in person']));
  b.push(path('M82 206V95H276'), badge(82, 150, 1), lines(98, 147, ['gets Touchdown,', "Intune's own channel"]));
  b.push(path('M150 234H276'), badge(168, 234, 2), lines(182, 212, ['device', 'certificate']), lines(182, 250, ['reports out,', 'checklist in']));
  // the relay
  up(300, 206, 124, 3, ['managed identity:', 'is it ours? group tag']);
  up(480, 206, 124, 4, ['managed identity,', 'one mailbox only'], { color: HOT });
  up(688, 206, 124, 5, ['webhook link,', 'alert text'], { color: HOT });
  const T = S.map(x => x + 16);
  up(T[0], 262, 346, 6, ['changes'], { dash: true });
  up(T[1], 262, 346, 7, ['status,', 'queues']);
  up(T[2], 262, 346, 8, ['reads', 'the links']);
  up(T[3], 262, 346, 9, ['history,', 'place of an IP']);
  up(T[4], 262, 346, 10, ['reads lists,', 'adds records']);
  // the web app
  up(T[0], 510, 426, 11, ['ticket'], { dash: true });
  up(T[1], 510, 426, 12, ['reads setups,', 'asks for a test']);
  up(T[2], 510, 426, 13, ['saves a link,', 'cannot read']);
  up(T[3], 510, 426, 14, ['messages of', 'both apps']);
  up(T[4], 510, 426, 15, ['saves lists,', 'opens records']);
  // people
  b.push(box(14, 346, 136, 220, 'Admins, viewers', ['in a browser']), text(24, 418, 'Admin', { bold: true }), lines(24, 434, ['everything, also', 'policy records'], { fill: SOFT }), text(24, 484, 'Viewer', { bold: true }), lines(24, 500, ['setups, with names,', 'without records'], { fill: SOFT }));
  b.push(path('M150 386H276', { dash: true }), badge(168, 386, 16), text(182, 378, 'short ticket'), lines(182, 402, ['live changes', '(optional)']));
  b.push(path('M150 538H276'), badge(168, 538, 17), lines(182, 516, ['Microsoft', 'sign-in']), text(182, 554, 'pages, data'));
  b.push(path('M82 566V632'), badge(82, 599, 18), lines(98, 596, ['signs in, MFA if', 'you require it']));
  b.push(box(14, 632, 200, 56, 'Microsoft Entra ID', ['your Microsoft 365 tenant'], { fill: '#f5f6f7' }));
  b.push(box(872, 346, 114, 96, 'Records reader', ['a person with', 'an Azure role,', 'not a page']));
  b.push(path('M872 386H816'), badge(851, 386, 19));
  b.push(rect(872, 496, 114, 84, { dash: true }), text(882, 516, 'TV with a code', { bold: true }), lines(882, 533, ['totals only,', 'no Microsoft', 'sign-in'], { fill: SOFT }));
  b.push(path('M872 538H816', { dash: true }), badge(851, 538, 20));
  // legend
  b.push(path('M262 636H296'), text(304, 640, 'Starts at the side that opens the connection'), path('M590 636H624', { color: HOT }), text(632, 640, 'Alerts, with names'), path('M810 636H844', { dash: true }), text(852, 640, 'Only if switched on'));
  b.push(lines(262, 662, ['Every connection is HTTPS on port 443. The relay and the web app sign in with managed identities. No key or password is stored for that.', 'The numbers are explained in the table of the review document.'], { fill: SOFT, step: 17 }));
  save('overview.svg', 700, 'Touchdown overview', 'New computer, the relay, storage, Key Vault, logs, SignalR and web app in the customer\'s Azure, Intune, Exchange and Entra in the Microsoft 365 tenant, Teams or Slack, and the people. 20 numbered connections, explained in the table of the review document.', b);
}

// ---------------------------------------------------------------- 2. data
{
  const b = [], X = [258, 316, 374, 432, 490, 548, 606], heads = [['Name,', 'email'], ['Computer,', 'serial'], ['Internet', 'address'], ['Approx.', 'location'], ['Policy', 'answer'], ['Reason to', 'decline'], ['Log', 'lines']];
  const H = 39; let y = 78;
  b.push(text(14, 24, 'Touchdown: personal data, and where it stays', { bold: true, size: 16 }));
  b.push(text(14, 66, 'Place', { bold: true }), text(652, 66, 'How long', { bold: true }), text(826, 66, 'Who can read it', { bold: true }));
  heads.forEach((h, i) => b.push(lines(X[i], 51, h, { bold: true, at: 'middle' })));
  const band = (name, color, fill, rows) => {
    b.push(rect(14, y, 972, 24 + rows.length * H, { fill, stroke: color, r: 3 }), text(24, y + 17, name, { bold: true, fill: color })); y += 24;
    for (const [title, sub, dots, keep, who] of rows) {
      b.push(`<path d="M14 ${y}H986" stroke="${color}" stroke-opacity=".35"/>`, text(24, y + 17, title, { bold: true }), text(24, y + 32, sub, { fill: SOFT }));
      [...dots].forEach((d, i) => { if (d !== '-') b.push(`<circle cx="${X[i]}" cy="${y + 20}" r="6" fill="${d === 'x' ? color : '#fff'}" stroke="${color}" stroke-width="2"/>`); });
      b.push(lines(652, y + (keep.length > 1 ? 17 : 24), keep), lines(826, y + (who.length > 1 ? 17 : 24), who)); y += H;
    }
    y += 8;
  };
  band('On the computer', SOFT, '#f7f8f9', [
    ['Local logs', 'C:\\ProgramData\\Touchdown\\Logs', 'xx--x-x', ['Until Touchdown is', 'uninstalled'], ['Administrators of', 'that computer']],
    ['Progress file', "in the person's own profile", '----x--', ['Stays there, also after', 'Touchdown is uninstalled'], ['That person, and', 'administrators']],
    ['Registry note, event log', 'who the setup was for, and the result', 'x------', ['Note: until uninstalled.', 'Event log: Windows rules'], ['By Windows default, all', 'who use that computer']],
  ]);
  band('In your Azure subscription', BLUE, PALE, [
    ['Memory of the relay', 'for the look-up of the place', '--xx---', ['Up to 12 hours'], ['No page shows the', 'internet address']],
    ['Work storage, table Runs', 'what Live and Metrics show', 'xx-xx-x', ['30 days after last report.', 'Unfinished: 365 days'], ['Admins and viewers']],
    ['Work storage, queues', 'alerts and history on their way', 'xx--xxx', ['Alerts wait up to 6 days.', 'Failed ones: up to 7 days'], ['No page shows them']],
    ['Records storage, policy records', 'one record for each answer', 'xx--xx-', ['Protected 365 days. After', 'that until you delete them'], ['Admins, and records', 'readers in Azure']],
    ['Records storage, lists', 'admins, viewers, who gets email', 'x------', ['Until you delete them'], ['Admins']],
    ['Web app storage, TVs', 'optional. The ID of who added one', '-------', ['A code: up to 24 hours.', 'A TV: one year at most'], ['Admins, without', 'the code']],
    ['Logs, history of events', 'table TouchdownEvents_CL', 'xx--x-x', ['365 days'], ['People you give', 'access to the logs']],
    ['Logs, messages of the apps', 'FunctionAppLogs, with IDs of admins', '-x-----', ['30 days'], ['People you give', 'access to the logs']],
    ['SignalR (optional)', 'changes pass through to open pages', 'xx-xx-x', ['Touchdown stores', 'nothing there'], ['Admins and viewers', 'with Live open']],
  ]);
  band('Leaves Azure', HOT, WARM, [
    ['Alerts in Teams or Slack', 'or by email, as you choose', 'xx--xoo', ['Your rules there'], ['Everyone in the channel,', 'or who gets the email']],
    ['Daily summary by email', 'optional, with a CSV file', 'xx--x-o', ['Your rules there. Also', 'a copy in Sent Items'], ['Who gets the email']],
  ]);
  const dot = (x, c, f) => `<circle cx="${x}" cy="${y + 14}" r="6" fill="${f}" stroke="${c}" stroke-width="2"/>`;
  b.push(dot(22, INK, INK), text(36, y + 18, 'is there'), dot(106, INK, '#fff'), text(120, y + 18, 'only when this alert place shows technical details (on unless you turn it off). The serial number in an alert follows the same switch.'));
  b.push(lines(14, y + 40, ["Internet address: the relay asks your own Log Analytics workspace for the approximate place. No other look-up service is used. -ImagedAt:$false turns it off.", 'Table Runs also keeps a small row for each computer with its device ID and daily counts. Nothing removes that row.',
    'The progress file holds a reason to decline only until it is handed over. The days are the ones a new setup gets. You can change them.'], { fill: SOFT, step: 17 }));
  save('data.svg', y + 88, 'Personal data and where it stays', 'A table of every place that holds personal data: on the computer, in the customer\'s Azure, and where it leaves Azure, with how long it stays and who can read it.', b);
}

// ---------------------------------------------------------------- 3. one setup
{
  const b = [], X = { I: 70, C: 232, R: 486, S: 680, L: 810, A: 930 }, top = 84; let y = top + 14, n = 0;
  const who = { I: ['Intune', ''], C: ['New computer', 'runs Touchdown'], R: ['Relay', 'your Azure'], S: ['Storage', 'your Azure'], L: ['Live', 'your Azure'], A: ['Alerts', 'Teams, Slack, mail'] };
  const body = [], bands = [];
  const phase = (name, rows) => { const from = y; y += 14; rows(); y += 18; bands.push([name, from, y]); y += 8; };
  const go = (from, to, say, o = {}) => {
    y += 32; const a = X[from], z = X[to], d = z > a ? 1 : -1, c = o.color || INK;
    body.push(path(`M${a} ${y}H${z}`, { dash: o.back, color: c })); if (!o.back) body.push(badge(a, y, ++n, c));
    body.push(text(a + d * 16, y - 7, say, { at: d < 0 ? 'end' : undefined, halo: '#fff', fill: c }));
  };
  const self = (at, say) => { y += 30; body.push(`<rect x="${X[at] - 5}" y="${y - 13}" width="10" height="18" fill="${INK}"/>`, text(X[at] + 16, y, say, { halo: '#fff' })); };
  phase('Device setup', () => {
    go('C', 'I', 'Gets Touchdown');
    go('C', 'R', 'Is there a checklist? With certificate');
    go('R', 'I', 'Is this device ID yours? Remembered for 10 minutes');
    go('R', 'C', 'Checklist, or 403 when refused', { back: true });
    go('C', 'R', 'First report: setup started');
    go('R', 'S', 'Status, then the queues');
    go('R', 'A', 'Autopilot enrollment started', { color: HOT });
    go('L', 'S', 'Reads setups');
    go('R', 'A', 'Pre-provisioning completed, if you use it', { color: HOT });
  });
  phase('At the desktop', () => {
    self('C', 'The person signs in, and the window opens');
    go('C', 'R', 'What changed, or a sign of life');
    go('C', 'R', 'Policy accepted or declined');
    go('R', 'S', 'The record first, then status');
    go('R', 'A', 'Policy accepted or declined', { color: HOT });
  });
  phase('End', () => {
    go('C', 'R', 'Done');
    go('R', 'A', 'The result: all right, or finished with problems', { color: HOT });
    self('C', 'Something still open? Looks again, for 24 hours with the computer on');
    go('C', 'R', 'What is right now');
    go('R', 'A', 'Ready to work, once all is right', { color: HOT });
    self('C', 'Cleans up. Logs and a few notes stay');
  });
  const end = y;
  b.push(text(14, 24, 'Touchdown: a setup from start to finish', { bold: true, size: 16 }));
  for (const [name, a, z] of bands) b.push(rect(14, a, 972, z - a, { fill: '#fff' }));
  for (const k in X) b.push(`<path d="M${X[k]} ${top}V${end}" stroke="${LINE}"/>`);
  for (const [name, a] of bands) b.push(text(X.I + 10, a + 17, name, { bold: true, fill: SOFT }));
  for (const k in X) { const mine = 'RSL'.includes(k), hot = k === 'A'; b.push(rect(X[k] - 54, 40, 108, 44, { fill: mine ? PALE : hot ? WARM : '#f5f6f7', stroke: mine ? BLUE : hot ? HOT : LINE }), text(X[k], who[k][1] ? 58 : 66, who[k][0], { bold: true, size: 13, at: 'middle' }), who[k][1] ? text(X[k], 75, who[k][1], { fill: SOFT, at: 'middle' }) : ''); }
  b.push(...body, lines(14, end + 20, ['Live asks again every few seconds while it is open. The computer looks for a new checklist every 15 minutes. Every call is checked as in 2 and 3.', 'No answer from the relay: the computer keeps its reports and sends them later. No report for 30 minutes during a setup: one alert "No contact".'], { fill: SOFT, step: 17 }));
  save('one-setup.svg', end + 46, 'One setup from start to finish', 'The order in which the computer, the relay, storage, the Live page and the alerts talk to each other during one setup.', b);
}
