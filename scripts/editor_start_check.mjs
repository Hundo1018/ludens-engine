// The editor's start on a phone, in headless Chrome as a phone's browser (docs/editor-web.md, "On a phone").
// usage: node scripts/editor_start_check.mjs <chrome> <url of the editor> [shot prefix]
// The page opens in portrait between the browser's bars. One tap on 開始 must ask for fullscreen and the landscape lock and
// leave the whole editor on screen, clear of a camera cut-out that is reported after the turn; leaving fullscreen (the back
// gesture) in portrait must offer the way back; in landscape between the bars the editor must be usable as it is, with
// every rail button on screen; a browser that refuses fullscreen and one with a mouse must never be stopped by the button.
import { writeFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';

const [chrome, base, prefix] = process.argv.slice(2);
const at = (query) => `${base.replace(/\/$/, '')}/?scenefile=hall.scene&offscreen&lang=zh-TW${query ?? ''}`;
let failed = 0;
const check = (name, ok, detail = '') => { if (!ok) failed++; console.log(`  [${ok ? 'PASS' : 'FAIL'}] ${name}${detail !== '' ? ` (${detail})` : ''}`); };
const until = async (p, expression, ms = 8000) => { for (let t = 0; t < ms; t += 100) { if (await p.js(expression)) return true; await p.sleep(100); } return false; };
// the button that has to be tapped before the editor shows, or null
const GATE = `(() => { const s = document.getElementById('splash'); if (!s || s.classList.contains('gone')) return null;
  const b = s.querySelector('button'); if (!b) return null; const r = b.getBoundingClientRect(); return { text: b.textContent, x: r.x, y: r.y, w: r.width, h: r.height }; })()`;
const tapGate = async (p) => { const g = await p.js(GATE); if (!g) return; const xy = [g.x + g.w / 2, g.y + g.h / 2]; await p.touch('touchStart', [xy]); await p.touch('touchEnd', []); };
const shot = async (p, name) => { if (!prefix) return; const r = await p.send('Page.captureScreenshot', { format: 'png' }); writeFileSync(`${prefix}_${name}.png`, Buffer.from(r.data, 'base64')); };
// [buttons at least 48 dp and inside the window, the narrowest in dp, 試玩 is in the rail: right under 重做, on its middle line]
const rail = async (p) => { const s = await p.state(), k = s.ui.k, r = s.ui.rects.rail, w = await p.js('innerWidth'), h = await p.js('innerHeight');
  return [r.filter((q) => q[2] / k >= 48 && q[0] >= 0 && q[1] >= 0 && (q[0] + q[2]) / k <= w + 0.5 && (q[1] + q[3]) / k <= h + 0.5).length, Math.min(...r.map((q) => q[2] / k)), Math.abs(r[5][0] + r[5][2] / 2 - r[4][0] - r[4][2] / 2) < 0.5 * k && r[5][1] >= r[4][1] + r[4][3]]; };
const FULL = 'document.fullscreenElement === document.documentElement';
const start = async (opts) => { const p = await openPage({ chrome, density: 2, phone: true, ...opts }); await until(p, 'window.shell.frames > 2'); return p; };

{
  console.log('editor-start: a 412 x 915 phone, opened in portrait');
  const p = await start({ url: at(), width: 412, height: 835 });
  const g = await p.js(GATE);
  check('the splash ends with a button', g !== null && g.text === '開始', JSON.stringify(g));
  check('it is a target of at least 48 x 48', g !== null && g.w >= 48 && g.h >= 48);
  await shot(p, 'portrait');
  // what the page asks for, and whether it was fullscreen by then: Android and Firefox refuse the lock before that
  await p.js(`(() => { const real = ScreenOrientation.prototype.lock; window.asked = [];
    ScreenOrientation.prototype.lock = function (o) { window.asked.push(o, !!document.fullscreenElement); return real.call(this, o); }; })()`);
  await tapGate(p);
  check('one tap: the page (its panels too, not the canvas alone) is fullscreen', await until(p, FULL));
  check('and then asked for landscape, once', await until(p, 'window.asked.length > 0') && (await p.js('String(window.asked)')) === 'landscape,true', `Chrome locked ${p.locks}`);
  await p.resize(915, 412); // the phone turns
  check('the button is gone', await until(p, `${GATE} === null`));
  await p.sleep(500);
  let r = await rail(p);
  check('915 x 412: six rail buttons of 56 dp, 試玩 under the others', r[0] === 6 && Math.round(r[1]) === 56 && r[2], String(r));
  // Android tells the page about the cut-out on its own, not with a resize
  await p.send('Emulation.setSafeAreaInsetsOverride', { insets: { left: 40 } }); await p.sleep(500);
  const x = async () => { const s = await p.state(); return Math.round(s.ui.rects.rail[0][0] / s.ui.k); };
  check('a 40 px cut-out on the left, reported after the turn: the rail starts to its right', (await x()) >= 40, `rail at ${await x()}`);
  await shot(p, 'fullscreen');
  await p.send('Emulation.setSafeAreaInsetsOverride', { insets: { right: 40 } }); await p.sleep(500);
  check('the phone turned over, the cut-out on the right: the rail is back at the edge', (await x()) < 40, `rail at ${await x()}`);
  await p.send('Emulation.setSafeAreaInsetsOverride', { insets: {} });
  const set = await p.js(`window.game.display('fps 60')`); await p.sleep(500);
  check('a display setting that arrives later (fps 60) does not leave fullscreen', set === 0 && await p.js(FULL), `set ${set}`);
  await p.js('document.exitFullscreen()'); await p.resize(412, 835); // the back gesture; the lock goes with it
  check('back in portrait: a button to continue', await until(p, `${GATE}?.text === '繼續'`));
  await tapGate(p); await tapGate(p); // a double tap: the second request comes while the first is still open
  check('a double tap: fullscreen again', await until(p, FULL) && await until(p, `${GATE} === null`));
  await p.js('document.exitFullscreen()'); await p.resize(412, 835);
  check('and the button still returns after it', await until(p, `${GATE}?.text === '繼續'`));
  await tapGate(p); await until(p, FULL);
  await p.js('document.exitFullscreen()'); await p.resize(800, 280);
  await until(p, '!document.fullscreenElement && innerHeight === 280'); await p.sleep(500);
  r = await rail(p);
  check('800 x 280 between the bars: no button in the way, six rail buttons on screen', (await p.js(GATE)) === null && r[0] === 6, String(r));
  await shot(p, 'bars');
  p.close(); for (const q of p.problems) check(q, false);
}
{
  console.log('editor-start: a browser that refuses fullscreen');
  const p = await start({ url: at(), width: 412, height: 835 });
  await p.js(`Element.prototype.requestFullscreen = () => Promise.reject(new TypeError('refused'))`);
  await tapGate(p);
  check('the tap still opens the editor', await until(p, `${GATE} === null`) && !(await p.js('!!document.fullscreenElement')));
  await p.resize(800, 280); await p.sleep(300); await p.resize(412, 835); await p.sleep(300);
  check('and the button does not come back', (await p.js(GATE)) === null);
  p.close(); for (const q of p.problems) check(q, false);
}
{
  console.log('editor-start: a desktop window');
  const p = await openPage({ chrome, url: at(), width: 1280, height: 720 });
  await p.send('Emulation.setTouchEmulationEnabled', { enabled: false });
  await p.send('Page.reload'); await until(p, 'window.shell?.frames > 2');
  check('no button', (await p.js(GATE)) === null && await p.js(`document.getElementById('splash').classList.contains('gone')`));
  p.close(); for (const q of p.problems) check(q, false);
}
console.log(failed ? `editor-start: ${failed} failed` : 'editor-start: ok');
process.exit(failed ? 1 : 0);
