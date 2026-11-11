// Renders promo.html frame by frame through headless Chrome (DevTools protocol, no dependencies).
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.resolve(here, '../../build/promo');
const frames = path.join(out, 'frames');
const FPS = Number(process.env.FPS || 30), PORT = 9377;
const T = JSON.parse(readFileSync(path.join(out, 'timings.json'), 'utf8'));
rmSync(frames, { recursive: true, force: true }); mkdirSync(frames, { recursive: true });

const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', [
  '--headless=new', `--remote-debugging-port=${PORT}`, '--window-size=1280,720', '--hide-scrollbars',
  '--force-device-scale-factor=1', `--user-data-dir=${path.join(out, 'chrome-profile')}`, '--no-first-run',
  'file://' + path.join(here, 'promo.html'),
], { stdio: 'ignore' });

const sleep = ms => new Promise(r => setTimeout(r, ms));
let target;
for (let i = 0; i < 50 && !target; i++) {
  await sleep(200);
  try { target = (await (await fetch(`http://127.0.0.1:${PORT}/json`)).json()).find(t => t.type === 'page'); } catch {}
}
if (!target) { chrome.kill(); throw new Error('Chrome did not start'); }
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise(r => ws.addEventListener('open', r));
let id = 0; const pending = new Map();
ws.addEventListener('message', e => { const m = JSON.parse(e.data); if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); } });
const send = (method, params = {}) => new Promise(res => { pending.set(++id, m => res(m.result)); ws.send(JSON.stringify({ id, method, params })); });
const evaluate = expression => send('Runtime.evaluate', { expression, awaitPromise: true });

await send('Emulation.setDeviceMetricsOverride', { width: 1280, height: 720, deviceScaleFactor: 1, mobile: false });
await sleep(500);
await evaluate(`window.setup(${JSON.stringify(T)})`);
const only = process.env.ONLY ? process.env.ONLY.split(',').map(Number) : null;   // ONLY=3.2,10 → stills for review
const times = only ?? Array.from({ length: Math.ceil(T.total * FPS) }, (_, i) => i / FPS);
for (let i = 0; i < times.length; i++) {
  await evaluate(`window.seek(${times[i]})`);
  const shot = await send('Page.captureScreenshot', { format: 'jpeg', quality: 93 });
  writeFileSync(path.join(frames, (only ? `still_${times[i]}` : `f${String(i).padStart(5, '0')}`) + '.jpg'), Buffer.from(shot.data, 'base64'));
  if (!only && i % 150 === 0) console.log(`frame ${i}/${times.length}`);
}
ws.close(); chrome.kill();
console.log('done', times.length);
