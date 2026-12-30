// The bug report in a real page (#156, docs/playtest.md): play with real frame times, F10, a note, save; reload; open the file.
// usage: node scripts/bug_report_web.mjs <chrome> <base url> <out-prefix>
// The page runs with ?offscreen (headless Chrome loses the WebGPU device when a page draws to its canvas), so for the pictures
// the frame read back from the module is put where the canvas is.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, base, prefix] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'bug-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check',
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader', '--window-size=1100,800', '--window-position=0,0',
  '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('bug_report_web: timed out'); done(1); }, 240000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0, failed = 0, passed = 0; const pending = new Map();
const need = (cond, what) => { console.log(`  [${cond ? 'PASS' : 'FAIL'}] ${what}`); cond ? passed++ : failed++; };
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result ?? m.error); pending.delete(m.id); }
  if (m.method === 'Runtime.consoleAPICalled' && process.env.VERBOSE) console.log('console:', m.params.args.map((a) => a.value ?? a.description).join(' ').slice(0, 600));
  if (m.method === 'Runtime.exceptionThrown') need(false, 'page exception: ' + m.params.exceptionDetails.exception?.description);
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (expression, ms = 15000) => { for (let t = 0; t < ms; t += 50) { if (await js(expression)) return true; await sleep(50); } return false; };
const KEYS = { KeyW: ['w', 87], KeyA: ['a', 65], KeyD: ['d', 68], KeyP: ['p', 80], Space: [' ', 32], F10: ['F10', 121], Escape: ['Escape', 27] };
const key = (type, code) => send('Input.dispatchKeyEvent', { type, code, key: KEYS[code][0], windowsVirtualKeyCode: KEYS[code][1], ...(type === 'keyDown' && KEYS[code][0].length === 1 ? { text: KEYS[code][0] } : {}) });
const tap = async (code) => { await key('keyDown', code); await sleep(40); await key('keyUp', code); };
const click = async (find) => {
  const p = JSON.parse(await js(`JSON.stringify((() => { const e = ${find}; if (!e) return null; const b = e.getBoundingClientRect(); return [b.left + b.width / 2, b.top + b.height / 2]; })())`));
  if (!p) throw new Error('nothing to click: ' + find);
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: p[0], y: p[1], button: 'left', clickCount: 1 });
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: p[0], y: p[1], button: 'left', clickCount: 1 });
};
const named = (text) => `[...document.querySelectorAll('.bug button, .bug-ask')].find((b) => b.textContent === ${JSON.stringify(text)})`;
const STILL = `(async () => {
  const s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
  x.app_request_capture(app);
  for (let i = 0; i < 300 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const p = x.app_capture_ptr(app); if (p === 0n) return false;
  const pitch = x.app_capture_pitch(app), w = c.width, h = c.height, d = s.rt.bytes(p, pitch * h).slice();
  x.app_capture_release(app);
  document.getElementById('still')?.remove();
  const still = Object.assign(document.createElement('canvas'), { id: 'still', width: w, height: h }), img = new ImageData(w, h), at = c.getBoundingClientRect();
  for (let y = 0; y < h; y++) img.data.set(d.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
  for (let q = 3; q < img.data.length; q += 4) img.data[q] = 255;
  still.getContext('2d').putImageData(img, 0, 0);
  still.style.cssText = 'position:fixed;z-index:1;pointer-events:none;margin:0;left:' + at.left + 'px;top:' + at.top + 'px;width:' + at.width + 'px;height:' + at.height + 'px';
  c.after(still);
  return true;
})()`;
const shot = async (name) => { need(await js(STILL), `picture ${name}`); await save(name); await js(`document.getElementById('still').remove()`); };
const save = async (name) => writeFileSync(`${prefix}_${name}.png`, Buffer.from((await send('Page.captureScreenshot', { format: 'png' })).data, 'base64'));
const open = async (query) => {
  await send('Page.navigate', { url: `${base}/index.html?offscreen&${query}` });
  await until('window.shell && window.shell.frames > 20 || (window.shell && window.shell.error)', 60000);
  const err = await js('window.shell && window.shell.error');
  if (err) { console.log('page error: ' + err); done(1); }
};
const size = (width, height, mobile = false) => send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 2, mobile });
// how many colours a PNG has when it is drawn 48 x 27: an empty canvas has one
const colours = (bytes) => `(async () => {
  const im = await createImageBitmap(new Blob([${bytes}], { type: 'image/png' }));
  const c = new OffscreenCanvas(48, 27), g = c.getContext('2d'); g.drawImage(im, 0, 0, 48, 27);
  const d = g.getImageData(0, 0, 48, 27).data, s = new Set(); for (let i = 0; i < d.length; i += 4) s.add(d[i] >> 4 << 8 | d[i + 1] >> 4 << 4 | d[i + 2] >> 4);
  return { w: im.width, h: im.height, colours: s.size }; })()`;

await send('Runtime.enable');
await send('Page.enable');
await send('Page.setDownloadBehavior', { behavior: 'allow', downloadPath: profile });
await size(1000, 720);

await open('seed=4&scene=arena&lang=zh-TW');
need(await js(`!document.querySelector('.bug-ask')`), 'without ?report: no button');
await tap('F10');
await sleep(200);
need(await js(`!document.querySelector('dialog') && !window.game.bugHold()`), 'without ?report: F10 does nothing');

await open('report&seed=4&scene=arena&lang=zh-TW');
await shot('button');
await key('keyDown', 'KeyW');
await sleep(700);
await tap('Space');
await key('keyDown', 'KeyD');
await js(`window.game.console('spawn')`);
await sleep(900);
await key('keyUp', 'KeyW');
await js(`window.game.console('spawn')`);
await sleep(500); // D is still down when the key is pressed
await tap('F10');
need(await until(`document.querySelector('dialog img')?.naturalWidth > 0`), 'F10 opens the panel with the screenshot');
const held = await js('window.game.hash()');
await send('Input.insertText', { text: '卡在箱子裡' });
await tap('KeyP'); // a key of the game (pause), typed into the note
await tap('KeyW');
await sleep(500);
need(await js('window.game.hash()') === held && await js('window.game.bugHold()'), 'the game stands still while the note is typed');
await shot('note');
await click(named('儲存'));
need(await until('window.shell.bug.last'), 'saved');
await key('keyUp', 'KeyD');
const report = await js('btoa(String.fromCharCode(...window.shell.bug.last.bytes))');
const name = await js('window.shell.bug.last.name');
need(/^report-\d{4}-\d\d-\d\d-\d\d-\d\d-\d\d\.ludensbug$/.test(name), `file ${name}, ${Buffer.from(report, 'base64').length} bytes`);
const from = await js('window.game.state().tick');
need(await until(`window.game.state().tick > ${from} + 5`) && !(await js('window.game.bugHold()')), 'the game runs on after saving');
need(!(await js('window.game.state().paused')), 'the P typed into the note did not pause the game');
await shot('saved');

// another page load: the developer's
const FILE = `Uint8Array.from(atob(window.__file), (c) => c.charCodeAt(0))`;
const drop = `(() => { const d = new DataTransfer(); d.items.add(new File([${FILE}], 'a.ludensbug')); window.dispatchEvent(new DragEvent('drop', { dataTransfer: d, bubbles: true, cancelable: true })); })()`;
await open('report&lang=zh-TW');
await js(`window.__file = ${JSON.stringify(report)}; 0`);
const r = await js(`(() => { const r = window.game.bugLoad(${FILE}); window.__r = r; return { same: r.same, hash: r.hash, end: r.end, start: r.start, note: r.note, seed: r.seed, scene: r.scene }; })()`);
need(r.same && r.hash === held && r.note === '卡在箱子裡pw' && r.seed === '4' && r.scene === 'arena', `opened after a reload: frame ${r.end}, the tester's hash ${r.hash}, seed and note`);
const pic = await js(colours('window.__r.screenshot'));
need(pic.w === 960 && pic.h === 540 && pic.colours > 8, `the screenshot is the game's picture: ${pic.w} x ${pic.h}, ${pic.colours} colours`);
await js('window.game.bugHold(false)');
await sleep(300);
await js(drop);
need(await until(`document.querySelector('.bug-at h2')?.textContent === '第 ${r.end} 格' && window.game.hash() === '${held}'`), 'dropped on the page: the same frame and hash');
await sleep(700);
need(await js('window.game.hash()') === held, 'it stands there');
await shot('opened');
// nothing takes away the panel that lets the game run on: F10, another file; a hidden tab leaves the frame as it is
await tap('F10');
await js(`window.__good = window.__file; window.__file = btoa('not a report, but long enough to read'); 0`);
await js(drop);
need(await until(`document.querySelector('.bug-at .told')?.textContent === '無法開啟這個檔案'`) && await js(`!!${named('繼續')} && !document.querySelector('dialog') && window.game.hash() === '${held}'`), 'F10 and a bad file leave the opened report');
await js(`window.game.suspend(1); window.game.resume(5000); 0`);
await sleep(300);
need(await js('window.game.hash()') === held, 'a hidden tab leaves its frame');
await click(named('繼續'));
need(await until(`window.game.hash() !== '${held}'`) && await js(`!document.querySelector('.bug-at')`), 'and runs on with 繼續');

// a file that is not one, and a report of another build
await js(`window.__file = btoa('not a report, but long enough to read'); 0`);
await js(drop);
need(await until(`document.querySelector('.bug-at .bad')?.textContent === '無法開啟這個檔案'`) && !(await js('window.game.bugHold()')), 'another file is refused and the game runs on');
await click(named('OK'));

// cancel, by the button and by Escape; a second F10 while the panel is open
await click(named('回報問題'));
need(await until(`document.querySelector('dialog')?.open`), 'the button opens the panel');
await tap('F10');
await sleep(200);
need(await js(`document.querySelectorAll('dialog').length`) === 1, 'F10 again: still one panel');
await tap('Escape');
need(await until(`!document.querySelector('dialog') && !window.game.bugHold()`), 'Escape closes it and the game runs on');

need(await js(`document.activeElement !== document.querySelector('.bug-ask')`), 'the button does not keep the focus (Enter is the game\'s)');
// a note survives a cancel and a wrong file
await click(named('回報問題'));
await until(`document.querySelector('dialog')?.open`);
await send('Input.insertText', { text: 'typed once' });
await js(`(() => { const d = new DataTransfer(); d.items.add(new File(['nothing at all in here'], 'b.ludensbug')); const i = document.querySelector('dialog input'); i.files = d.files; i.dispatchEvent(new Event('change')); })()`);
need(await until(`document.querySelector('dialog .told')`) && await js(`document.querySelector('dialog textarea').value`) === 'typed once', 'a wrong file: said in the panel, the note stays');
await shot('wrong_file');
await tap('Escape');
await until(`!document.querySelector('dialog')`);
await click(named('回報問題'));
need(await until(`document.querySelector('dialog textarea')?.value === 'typed once'`), 'a cancelled note is there in the next panel');
await click(named('取消'));

// a trap: the frame loop is dead, the report is still written, at once, and opens before the frame
await js(`window.game.console('crash')`);
need(await until('window.shell.error'), 'the game trapped');
await click(named('回報問題'));
await until(`document.querySelector('dialog')?.open`);
await click(named('儲存'));
need(await until('window.shell.bug.last', 1000), 'its report is saved within a second');
const broke = await js('btoa(String.fromCharCode(...window.shell.bug.last.bytes))');
await open('report&lang=zh-TW');
await js(`window.__file = ${JSON.stringify(broke)}; 0`);
await js(drop);
need(await until(`/^下一格出錯：/.test(document.querySelector('.bug-at .bad')?.textContent ?? '')`), 'and opens before the failed frame');
await shot('trap');

// a phone, both ways round
await send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
for (const [w, h, what] of [[844, 390, 'landscape'], [390, 844, 'portrait'], [320, 568, 'small']]) {
  await size(w, h, true);
  await open('report&lang=zh-TW');
  await shot(`${what}_button`);
  await click(named('回報問題'));
  await until(`document.querySelector('dialog img')?.naturalWidth > 0`);
  await shot(what);
  const fit = JSON.parse(await js(`JSON.stringify((() => { const d = document.querySelector('dialog'), b = d.getBoundingClientRect(); const q = [...d.querySelectorAll('button, label')].map((e) => e.getBoundingClientRect());
    return { inside: b.left >= 0 && b.right <= innerWidth && b.top >= 0 && b.bottom <= innerHeight, small: Math.min(...q.map((r) => r.height)), scroll: d.scrollHeight - d.clientHeight, wide: d.scrollWidth - d.clientWidth }; })())`));
  need(fit.inside && fit.small >= 48 && fit.scroll <= 0 && fit.wide <= 0, `${what} ${w} x ${h}: the panel fits without scrolling, buttons ${fit.small} px high ${JSON.stringify(fit)}`);
  await js(`document.querySelector('dialog').close()`);
  const over = await js(`(() => { const a = document.querySelector('.bug-ask').getBoundingClientRect(); return [...document.querySelectorAll('.vpad-btn')].filter((e) => { const b = e.getBoundingClientRect(); return b.width && a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom; }).map((e) => e.textContent); })()`);
  await js(`window.shell.bug.open(${FILE.replace('window.__file', JSON.stringify(report))})`);
  await sleep(300);
  await shot(`${what}_opened`);
  const at = JSON.parse(await js(`JSON.stringify((() => { const d = document.querySelector('.bug-at'), b = d.getBoundingClientRect(); return { inside: b.left >= 0 && b.right <= innerWidth && b.top >= 0 && b.bottom <= innerHeight, scroll: d.scrollHeight - d.clientHeight }; })())`));
  need(at.inside && at.scroll <= 0, `${what}: an opened report fits beside the game ${JSON.stringify(at)}`);
  need(over.length === 0, `${what}: the button lies on no pad button ${over}`);
}
need(!(await js('window.shell.error')), 'no page error');
console.log(`bug_report_web: ${passed} / ${passed + failed} checks`);
done(failed ? 1 : 0);
