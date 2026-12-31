// Takes pictures of pages with a hidden Microsoft Edge, to look at them side by side. Nothing leaves this PC.
//   node Dev/design/shoot.mjs <folder> <address> [address ...]     each address wide, laptop and phone, dark and light
//   node Dev/design/shoot.mjs jobs.json                            a list of { url, out, w, h, scheme, wait, eval, full, mobile, scale }
// For example, with the pretend server running:  node Dev/design/shoot.mjs out http://127.0.0.1:8797/board?case=many
import { spawn } from 'node:child_process';
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
const args = process.argv.slice(2), port = 9300 + Math.floor(Math.random() * 500), sleep = ms => new Promise(r => setTimeout(r, ms));
if (!args.length) { console.log('Say what to take pictures of. The first lines of this file show how.'); process.exit(1); }
const sizes = [['wide', 1920, 1080], ['laptop', 1366, 768], ['phone', 390, 844, true]];
const jobs = args[0].endsWith('.json') ? JSON.parse(readFileSync(args[0], 'utf8')) : args.slice(1).flatMap(url => sizes.flatMap(([n, w, h, mobile]) => ['dark', 'light'].map(scheme => ({ url, w, h, mobile, scheme, full: true, wait: 1500, out: join(args[0], `${url.replace(/^\w+:\/\/[^/]+\//, '').replace(/[^\w]+/g, '-')}-${n}-${scheme}.png`) }))));
const exe = [process.env['ProgramFiles(x86)'], process.env.ProgramFiles].map(p => join(p || '', 'Microsoft/Edge/Application/msedge.exe')).find(existsSync); if (!exe) { console.log('Microsoft Edge was not found.'); process.exit(1); }
const own = mkdtempSync(join(tmpdir(), 'td-shots-')), edge = spawn(exe, ['--headless=new', '--disable-gpu', '--no-first-run', '--hide-scrollbars', '--remote-debugging-port=' + port, '--user-data-dir=' + own, 'about:blank'], { stdio: 'ignore' });
let bad = 0;
try {
  let info; for (let i = 0; i < 50 && !info; i++) { await sleep(200); try { info = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json(); } catch { } }
  if (!info) throw new Error('Microsoft Edge did not start.');
  const ws = new WebSocket(info.webSocketDebuggerUrl); await new Promise(r => { ws.onopen = r; });
  let n = 0; const waiting = new Map(), errors = [];
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && waiting.has(m.id)) { waiting.get(m.id)(m.result || m); waiting.delete(m.id); } else if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text); };
  const send = (method, params = {}, sessionId) => new Promise(r => { const id = ++n; waiting.set(id, r); ws.send(JSON.stringify({ id, method, params, sessionId })); });
  for (const j of jobs) {
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' }), { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true }), s = (m, p) => send(m, p, sessionId); errors.length = 0;
    await s('Emulation.setDeviceMetricsOverride', { width: j.w, height: j.h, deviceScaleFactor: j.scale || 1, mobile: !!j.mobile });
    await s('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: j.scheme || 'light' }] });
    await s('Page.enable'); await s('Runtime.enable'); await s('Page.navigate', { url: j.url }); await sleep(j.wait || 900);
    for (const code of [].concat(j.eval || [])) { const a = await s('Runtime.evaluate', { expression: code, returnByValue: true }); if (j.say) console.log(JSON.stringify(a.result?.value ?? a.exceptionDetails?.exception?.description)); await sleep(j.after || 500); }
    let clip; if (j.full) { const m = await s('Page.getLayoutMetrics'); clip = { x: 0, y: 0, width: j.w, height: Math.min(Math.ceil(m.cssContentSize.height), j.max || 8000), scale: 1 }; if (m.cssContentSize.width > j.w + 1) { bad++; console.log(`  wider than the screen: ${Math.ceil(m.cssContentSize.width)} instead of ${j.w}`); } }
    if (j.out) { const shot = await s('Page.captureScreenshot', { format: 'png', captureBeyondViewport: !!j.full, ...(clip ? { clip } : {}) }); mkdirSync(dirname(j.out), { recursive: true }); writeFileSync(j.out, Buffer.from(shot.data, 'base64')); console.log(j.out); }
    for (const e of errors) { bad++; console.log('  error on the page: ' + e.split('\n')[0]); }
    await send('Target.closeTarget', { targetId });
  }
  await Promise.race([send('Browser.close'), sleep(2000)]); ws.close();
} catch (e) { bad++; console.log(e.message); } finally { edge.kill(); await sleep(500); try { rmSync(own, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 }); } catch { } }
process.exitCode = bad ? 1 : 0;
