// The settings page and the window on the computer, in the shared design. Loaded by build.mjs.
import { writeFileSync } from 'node:fs';
import { icon, page, here } from './build.mjs';

// ---- the window on the computer: softly see-through, with cards solid enough to read over any wallpaper
const winCss = `
/* Window tokens. The brand color (--w-brand) is the company's own; everything else is fixed. Alphas are checked by glass.mjs. */
.desk{--w-rail:light-dark(rgb(244 246 248/.84),rgb(26 29 33/.84));--w-card:light-dark(rgb(255 255 255/.93),rgb(30 33 37/.93));--w-ink:light-dark(#15181c,#f1f3f5);--w-soft:light-dark(#4a525b,#b9c0c8);
--w-line:light-dark(rgb(21 24 28/.12),rgb(255 255 255/.12));--w-edge:light-dark(rgb(255 255 255/.75),rgb(255 255 255/.16));--w-ctl:light-dark(#6f7780,#8a929b);--w-track:light-dark(#dfe3e7,#3a3f45);
--w-ok:light-dark(#136c43,#62cc92);--w-bad:light-dark(#a8231b,#ff9c90);--w-brand:#0b5c6b;--w-accent:light-dark(var(--w-brand),#8fd3e0);--w-on:#fff;
position:relative;height:660px;display:grid;place-items:center;overflow:hidden;margin-bottom:var(--s4);border-radius:var(--r-card)}
.desk::before{content:"";position:absolute;inset:0;background:radial-gradient(60% 80% at 62% 58%,light-dark(#4aa3ff,#2f6fe6),transparent 70%),radial-gradient(45% 60% at 40% 70%,light-dark(#2f6fe0,#1a47b8),transparent 70%),radial-gradient(40% 50% at 70% 30%,light-dark(#9fd0ff,#58a0ff),transparent 70%),light-dark(#cfe5fb,#0a1c4a)}
.desk.harsh::before{background:repeating-linear-gradient(115deg,#fff 0 46px,#101010 46px 92px,#ffd400 92px 138px,#e02020 138px 184px)}
.desk::after{content:"";position:absolute;left:0;right:0;bottom:0;height:44px;background:light-dark(rgb(238 242 247/.86),rgb(28 30 34/.86));backdrop-filter:blur(30px)}
.desk>figcaption{position:absolute;left:12px;top:10px;z-index:2;padding:2px 10px;border-radius:var(--r-pill);background:#000a;color:#fff;font-size:12px}
.win{position:relative;z-index:1;display:grid;grid-template-columns:224px 1fr;width:800px;border-radius:10px;overflow:hidden;color:var(--w-ink);font:13px/1.4 var(--font);
backdrop-filter:blur(48px) saturate(1.25);box-shadow:0 0 0 1px light-dark(rgb(0 0 0/.16),rgb(0 0 0/.5)),inset 0 0 0 1px var(--w-edge),0 24px 60px -12px rgb(0 0 0/.45)}
.win .rail{display:flex;flex-direction:column;padding:14px 16px 14px 20px;background:var(--w-rail)}
.win .co{font-size:12px;color:var(--w-soft);min-height:24px}
.win .av{width:40px;height:40px;border-radius:50%;display:grid;place-items:center;background:var(--w-brand);color:var(--w-on);font-size:15px;font-weight:600;margin:10px 0 8px}
.win .rail b{font-size:15px;font-weight:600}.win .rail .mail{font-size:12px;color:var(--w-soft);overflow-wrap:anywhere}
.win hr{width:100%;border:0;border-top:1px solid var(--w-line);margin:12px 0 4px}
.win dl{margin:0;flex:1}.win dt{font-size:12px;color:var(--w-soft);margin-top:6px}.win dd{margin:0}
.win .lnk{color:var(--w-accent);text-decoration:underline;font-size:12px}
.win .main{display:flex;flex-direction:column;background:var(--w-card);border-left:1px solid var(--w-line)}
.win .cap{display:flex;justify-content:flex-end;gap:26px;padding:10px 16px 0;color:var(--w-soft);height:30px}
.win .in{flex:1;padding:0 24px 14px}
.win h4{font:600 22px/1.3 "Segoe UI Variable Display","Segoe UI",system-ui,sans-serif;margin:0}.win .sub{color:var(--w-soft);margin-top:3px}
.win .prog{height:6px;border-radius:3px;background:var(--w-track);margin:12px 0 5px;overflow:hidden}.win .prog i{display:block;height:100%;border-radius:3px;background:var(--w-accent)}
.win .cnt{display:flex;justify-content:space-between;color:var(--w-soft);font-size:12px}
.win h5{font-size:13px;font-weight:600;margin:12px 0 2px}
.win .r{display:grid;grid-template-columns:20px 1fr auto;gap:0 10px;align-items:center;min-height:34px;padding:5px 0;border-bottom:1px solid var(--w-line)}
.win .r .n{font-size:14px}.win .r .d{grid-column:2;font-size:12px;color:var(--w-soft)}.win .r .d.bad{color:var(--w-bad)}
.win .r .s{font-size:12px;color:var(--w-soft);grid-row:1/span 2;grid-column:3;display:flex;gap:10px;align-items:center}.win .r .s.ok{color:var(--w-ok)}.win .r .s.bad{color:var(--w-bad)}
.win .m{width:20px;height:20px;align-self:start;margin-top:1px}.win .m.ok{color:var(--w-ok)}.win .m.bad{color:var(--w-bad)}.win .m.wait{color:var(--w-ctl)}.win .m.go{color:var(--w-accent)}
.win .b{display:inline-flex;align-items:center;justify-content:center;min-width:76px;min-height:32px;padding:0 14px;border-radius:6px;border:1px solid var(--w-ctl);background:none;color:var(--w-accent);font-weight:600;font-size:13px}
.win .b.f{background:var(--w-brand);border-color:var(--w-brand);color:var(--w-on)}
.win .ask{margin:10px -12px 0;padding:8px 12px 12px;border:1px solid var(--w-line);border-radius:8px;background:light-dark(rgb(21 24 28/.04),rgb(255 255 255/.05))}.win .ask .r{border:0}
.win .chk{display:flex;gap:8px;align-items:center;margin:8px 0 10px 30px}.win .chk i{width:16px;height:16px;border:1px solid var(--w-ctl);border-radius:3px}
.win .acts{display:flex;justify-content:flex-end;gap:8px}
.win .foot{display:flex;align-items:center;justify-content:space-between;gap:12px;min-height:46px;padding:8px 20px 8px 24px;border-top:1px solid var(--w-line);color:var(--w-soft);font-size:12px}
.small .desk{height:auto;padding:28px 0 60px}.small .win{zoom:.62}
`;
const M = { ok: '<svg class="m ok" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="10" fill="currentColor"/><path d="M5.5 10.3l3 3 6-6.4" fill="none" stroke="var(--w-card)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  bad: '<svg class="m bad" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="10" fill="currentColor"/><path d="M10 5v6.5M10 14.6v.2" fill="none" stroke="var(--w-card)" stroke-width="2.2" stroke-linecap="round"/></svg>',
  wait: '<svg class="m wait" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="9" fill="none" stroke="currentColor" stroke-width="1.6"/></svg>',
  go: '<svg class="m go" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="9" fill="none" stroke="var(--w-track)" stroke-width="2"/><path d="M10 1a9 9 0 0 1 9 9" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>' };
const r = (m, n, d, s, sc = '', btn = '', dc = '') => `<div class="r">${M[m]}<span class="n">${n}</span><span class="s ${sc}">${s}${btn}</span>${d ? `<span class="d ${dc}">${d}</span>` : ''}</div>`;
const B = (t, f) => `<span class="b${f ? ' f' : ''}">${t}</span>`;
const rail = `<div class="rail"><div class="co">Contoso</div><div class="av">JL</div><b>Jordan Lee</b><div class="mail">jordan.lee@contoso.example</div><hr><dl>${[['Computer name', 'LT-4F7K2M3'], ['Model', 'Dell Latitude 5450'], ['Serial number', '4F7K2M3'], ['Windows', 'Windows 11 Enterprise 25H2'], ['Memory', '16 GB'], ['Storage', '402 GB free of 475 GB'], ['Network', 'Connected (Office Wi-Fi)'], ['Setup started', '9:18 AM']].map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join('')}</dl><span class="lnk" style="margin-top:14px">Copy details</span></div>`;
const policyWait = r('wait', 'Computer use policy', 'You can answer this once setup is done.', 'Waiting');
const STATES = {
  working: ['Working', 'Finishing your setup', 'You can keep working while this finishes.', 40, '2 of 5 required steps done', '12 min', false,
    `<h5>For you to do</h5>${r('ok', 'Company Portal', '', 'Done', 'ok')}${r('ok', 'OneDrive', '', 'Backed up', 'ok')}<h5>Installing on its own</h5>${r('go', 'Microsoft 365 apps', 'Word, Excel and Outlook. This can take a while.', 'In progress')}${r('go', 'Microsoft Teams', 'Chat, calls and meetings.', 'In progress')}${r('ok', 'Security protection', '', 'Running', 'ok')}<div style="margin-top:8px">${policyWait}</div>`, ''],
  person: ['A step for the person', 'Finishing your setup', 'One step needs you.', 20, '1 of 5 required steps done', '6 min', false,
    `<h5>For you to do</h5>${r('ok', 'Company Portal', '', 'Done', 'ok')}${r('wait', 'OneDrive', 'Sign in with your work account so your files are backed up.', '', '', B('Sign in', 1))}<h5>Installing on its own</h5>${r('go', 'Microsoft 365 apps', 'Word, Excel and Outlook. This can take a while.', 'In progress')}${r('go', 'Microsoft Teams', 'Chat, calls and meetings.', 'In progress')}${r('ok', 'Security protection', '', 'Running', 'ok')}<div style="margin-top:8px">${policyWait}</div>`, ''],
  policy: ['The policy', 'One last step', 'Your computer is ready. Please answer the policy below to finish.', 100, '5 of 5 required steps done', '41 min', false,
    `<h5>Your part is done</h5>${r('ok', 'Company Portal', '', 'Done', 'ok')}${r('ok', 'OneDrive', '', 'Backed up', 'ok')}<h5>Installed for you</h5>${r('ok', 'Microsoft 365 apps', '', 'Installed', 'ok')}${r('ok', 'Microsoft Teams', '', 'Installed', 'ok')}<div class="ask">${r('wait', 'Computer use policy', '', '<span class="lnk">Read the policy</span>')}<div class="chk"><i></i>I have read and agree to the computer use policy.</div><div class="acts">${B('Decline')}${B('Accept', 1)}</div></div>`, ''],
  stuck: ['Not finished', "Some apps didn't finish", 'You can start using your computer. We\'ll keep trying in the background, and this will change to "You\'re all set" if they finish.', 60, '3 of 5 required steps done', '1 h 14 min', false,
    `<h5>Your part is done</h5>${r('ok', 'Company Portal', '', 'Done', 'ok')}${r('ok', 'OneDrive', '', 'Backed up', 'ok')}<h5>Installing on its own</h5>${r('bad', 'Microsoft 365 apps', "Taking longer than expected. Contact IT if it doesn't finish soon.", 'Not installed', 'bad', '', 'bad')}${r('ok', 'Microsoft Teams', '', 'Installed', 'ok')}${r('ok', 'Security protection', '', 'Running', 'ok')}<div style="margin-top:8px">${policyWait}</div>`, `<span class="acts">${B('Open a ticket', 1)}${B('Close for now')}</span>`],
  done: ['Done', "You're all set", 'Everything is installed and ready. Thanks for your patience.', 100, '5 of 5 required steps done', '43 min', true,
    `<h5>Your part is done</h5>${r('ok', 'Company Portal', '', 'Done', 'ok')}${r('ok', 'OneDrive', '', 'Backed up', 'ok')}<h5>Installed for you</h5>${r('ok', 'Microsoft 365 apps', '', 'Installed', 'ok')}${r('ok', 'Microsoft Teams', '', 'Installed', 'ok')}${r('ok', 'Security protection', '', 'Running', 'ok')}<div style="margin-top:8px">${r('ok', 'Computer use policy', '', 'Accepted', 'ok')}</div>`, `<span class="acts">${B('Close', 1)}</span>`],
};
const win = k => { const [, h, sub, pct, cnt, time, , rows, acts] = STATES[k]; return `<div class="win" role="img" aria-label="The Touchdown window: ${h}">${rail}<div class="main"><div class="cap"><span>&#x2500;</span>${acts ? '<span>&#x2715;</span>' : ''}</div><div class="in"><h4>${h}</h4><div class="sub">${sub}</div><div class="prog"${pct === 100 && k === 'done' ? ' style="--w-accent:var(--w-ok)"' : ''}><i style="width:${pct}%"></i></div><div class="cnt"><span>${cnt}</span><span>${time}</span></div>${rows}</div><div class="foot"><span>Need help? Contact the IT help desk.</span>${acts}</div></div></div>`; };
const desk = (k, harsh) => `<figure class="desk${harsh ? ' harsh' : ''}" style="margin-inline:0"><figcaption>${STATES[k][0]}${harsh ? ', over a harsh wallpaper' : ''}</figcaption>${win(k)}</figure>`;
writeFileSync(new URL('window.html', here), `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>The window on the computer - Touchdown</title>
<style>
${page('', '', '').match(/<style>\n([\s\S]*?)<\/style>/)[1]}${winCss}</style></head>
<body><main class="page" style="max-width:1000px"><div class="head"><div><h1>The window on the computer</h1><p class="soft">Softly see-through on Windows 11, plain and solid everywhere else. The wallpaper is drawn here to show it. Made-up person and computer.</p></div></div>
${['working', 'person', 'policy', 'stuck', 'done'].map(k => desk(k)).join('')}${desk('working', true)}</main></body></html>
`);

// ---- Settings (today: the builder). Same header as every page, sections on the left, the preview on the right, one bar to publish.
const side = [['Look', 1], ['Wording'], ['Apps and steps', 0, '6'], ['Policy'], ['Timing'], 0, ['Alerts', 0, '3'], ['People', 0, '4'], 0, ['History']];
const settings = `<main class="page"><div class="head"><div><h1>Settings</h1><p class="soft">What people see on a new computer, who gets alerts, and who may open these pages.</p></div><div class="pickers" role="region" aria-label="Changes"><span class="st s-warn">${icon('info')}2 changes are not published</span><button class="btn text" type="button">Undo</button><button class="btn main" type="button">Review and publish</button></div></div>
<div class="set">
  <nav class="side" aria-label="Settings sections">${side.map(s => s ? `<a href="#"${s[1] ? ' aria-current="page"' : ''}>${s[0]}${s[2] ? `<span class="tag">${s[2]}</span>` : ''}</a>` : '<hr>').join('')}</nav>
  <div class="cols">
    <div>
      <section class="panel"><h2>Look</h2><p>Click anything in the preview to change it.</p>
        ${[['Logo', 'Top left. PNG or JPG. We shrink it.', 'None', ''], ['Logo for dark mode', 'Optional. A white version works best.', 'None', ' dk'], ['Taskbar icon', 'A square picture.', 'None', '']].map(([n, d, v, c]) => `<div class="line"><div style="display:flex;gap:12px;align-items:center"><span class="hold${c}">${v}</span><span><b>${n}</b><small>${d}</small></span></div><button class="btn" type="button">Upload</button></div>`).join('')}
      </section>
      <section class="panel"><h2>Color and theme</h2><p>Buttons, the progress bar and links use your color.</p>
        <div class="f"><span>Your color</span><div style="display:flex;gap:8px;align-items:center">${['#0b5c6b', '#5b3fd6', '#1a5fd0', '#a8231b', '#17754a', '#3a3f45'].map((c, i) => `<button type="button" class="swatch" style="background:${c}" aria-label="Color ${i + 1}" aria-pressed="${!i}"></button>`).join('')}<input class="field" value="#0B5C6B" aria-label="Color as a code" style="width:110px;margin-left:8px"></div><small>Checked: white text on this color has enough contrast (7.4 to 1).</small></div>
        <div class="f"><span>Light or dark</span><div class="seg" role="group" aria-label="Light or dark"><button type="button" aria-pressed="true">Same as the computer</button><button type="button" aria-pressed="false">Always light</button><button type="button" aria-pressed="false">Always dark</button></div></div>
        <label class="f"><span>Company name</span><input class="field" value="Contoso"><small>Shown when there is no logo, and read out loud by screen readers.</small></label>
      </section>
      <section class="panel"><h2>See-through window</h2><p>On Windows 11 the window lets the wallpaper show through softly. Older computers get the plain look.</p>
        <label class="line"><span><b>Let the wallpaper show through</b><small>Turns itself off for high contrast, battery saver and remote sessions.</small></span><input class="sw" type="checkbox" checked></label>
      </section>
    </div>
    <aside class="preview small" aria-label="What people will see. The person and computer are made up.">
      <div style="display:flex;flex-wrap:wrap;gap:8px;justify-content:space-between;margin-bottom:12px"><div class="seg" role="group" aria-label="Moment">${['Installing', 'Problems', 'Policy', 'Decline', 'Done'].map((t, i) => `<button type="button" aria-pressed="${!i}">${t}</button>`).join('')}</div><div class="seg" role="group" aria-label="Preview in"><button type="button" aria-pressed="false">Light</button><button type="button" aria-pressed="true">Dark</button></div></div>
      ${desk('person').replace('<figcaption>A step for the person</figcaption>', '')}
      <p class="faint" style="font-size:12px;margin-top:-8px">A made-up example, not a real computer.</p>
    </aside>
  </div>
</div>
</main>`;
const setCss = winCss + `
.cols{display:grid;grid-template-columns:minmax(0,440px) minmax(0,1fr);gap:var(--s5);align-items:start}.preview{position:sticky;top:76px}
.hold{width:72px;height:44px;display:grid;place-items:center;border:1px solid var(--line);border-radius:var(--r-ctl);background:#fff;color:#565e67;font-size:12px}.hold.dk{background:#1e2125;color:#aab1b9}
.swatch{width:28px;height:28px;border-radius:50%;border:2px solid var(--card);box-shadow:0 0 0 1px var(--edge);cursor:pointer}.swatch[aria-pressed=true]{box-shadow:0 0 0 2px var(--accent)}
.savebar{margin-top:var(--s4)}.savebar>span:first-child{display:flex;align-items:center;gap:6px;flex-wrap:wrap}
@media (max-width:1100px){.cols{grid-template-columns:1fr}.preview{position:static;order:-1}}
@media (max-width:640px){.small .win{zoom:.42}.savebar{flex-direction:column;align-items:stretch}.savebar .btn{flex:1}}
`;
writeFileSync(new URL('settings.html', here), page('Settings', 'Settings', settings, setCss));

// A dialog, an error and the Alerts section, to show the rules for those.
const alerts = `<main class="page"><div class="head"><div><h1>Settings</h1><p class="soft">What people see on a new computer, who gets alerts, and who may open these pages.</p></div></div>
<div class="set">
  <nav class="side" aria-label="Settings sections">${side.map(s => s ? `<a href="#"${s[0] === 'Alerts' ? ' aria-current="page"' : ''}>${s[0]}${s[2] ? `<span class="tag">${s[2]}</span>` : ''}</a>` : '<hr>').join('')}</nav>
  <div style="max-width:760px">
    <div class="note s-bad" role="alert">${icon('bad')}<div><b>The alerts could not be loaded</b>Try again in a moment. Nothing was changed.<div style="margin-top:8px"><button class="btn" type="button">Try again</button></div></div></div>
    <section class="panel"><h2>Alerts</h2><p>Touchdown posts a message in Teams or Slack when something happens. It can only post, and never reads the channel.</p>
      ${[['IT alerts', 'Teams · Every alert', 'Last test arrived Dec 28, 2:14 PM'], ['HR policy', 'Slack · Policy answers, without technical details', 'Not tested yet'], ['Morning email', 'Email · Daily summary at 7:00 AM', 'Sent today, 7:00 AM']].map(([n, d, t]) => `<div class="line"><span><b>${n}</b><small>${d}</small><small class="faint">${t}</small></span><span style="display:flex;gap:4px"><button class="btn text" type="button">Send a test</button><button class="btn text" type="button">Edit</button><button class="btn text danger" type="button">Remove</button></span></div>`).join('')}
      <div style="margin-top:16px"><button class="btn" type="button">Add an alert place</button></div>
    </section>
    <div class="dialog" role="alertdialog" aria-modal="true" aria-labelledby="dh" aria-describedby="dd"><h2 id="dh">Remove IT alerts?</h2><p id="dd" class="soft">This alert place gets no more alerts, right away. The link is deleted from the key vault and cannot be brought back.</p><div class="acts"><button class="btn" type="button">Keep it</button><button class="btn danger" type="button">Remove alert place</button></div></div>
  </div>
</div></main>`;
writeFileSync(new URL('settings-alerts.html', here), page('Settings', 'Settings', alerts));
console.log('settings and window built');
