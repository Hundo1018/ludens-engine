// The editor's 屬性 tab, HTML drawn by the page (editor/web/panel.mjs, docs/editor-web.md), used with real touches and keys in
// headless Chrome on the hall of 413 bodies.
//
//   node scripts/editor_panel_check.mjs <chrome> <base url of build/editor-web> [<out-dir for pictures>]
//
// Exit 0 = every check passed. The parts run side by side, each in its own Chrome:
//   taps    every row of tests/data/editor_props_taps.txt: the tap sends that row's lines and no others. A second page gets
//           only the lines, and its scene hash is the same after every row
//   sizes   window sizes from 568 x 320 up, the tools at the right, larger text, a wider font, long names and numbers: each
//           control is at least 48 dp, inside the panel and on no other; no name or number is cut. Corners, gaps and texts
//           are those of the module's own pages (editor/skin.mojo)
//   hands   a menu over the panel, fingers that roll, scroll or come in twos, Ctrl+Z after a tap, what is off while playing,
//           the scene's selection box, ms per frame, 4200 taps in one session
//   glide   the list after a flick: a finger that stops it presses nothing. Pulled while another finger turns the camera.
//           It stays put when a material comes back
//   mouse   the same page on a computer: what it lights, what counts as a click, the scroll bar, the shell's console and photo
//           mode over the panel, what a screen reader is told, forced colours
//   broken  a panel script or style sheet that does not load: the page says so
import { mkdirSync, readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';

const [chrome, base, outDir] = process.argv.slice(2);
if (outDir) mkdirSync(outDir, { recursive: true });
const root = new URL('..', import.meta.url);
let failed = 0;
const check = (name, ok, detail = '') => { if (!ok) failed++; console.log(`  [${ok ? 'PASS' : 'FAIL'}] ${name}${detail !== '' ? ` (${detail})` : ''}`); };

// a control's name in the table and in the messages below -> where it is
const CELLS = ['x', 'y', 'z', '質量', '摩擦', '彈性', '重力', '線性阻尼', '角阻尼', '紅', '綠', '藍', '粗糙度', '金屬度', '貼圖層'];
const OTHERS = { 減少: '.bar .sq:first-child', 增加: '.bar .now + .sq', 步距: '.bar .step', 靜態: '.kind button:first-child', 動態: '.kind button:last-child',
  上一個材質: '.use .sq:first-child', 下一個材質: '.use .sq:last-child', 新增: '.acts button:nth-child(1)', 材質種類: '.acts button:nth-child(2)', 刪除: '.acts button:nth-child(3)' };
const find = (name) => (CELLS.includes(name) ? `[...document.querySelectorAll('.props .list button.cell')][${CELLS.indexOf(name)}]` : `document.querySelector('.props ${OTHERS[name]}')`);

/** The hall with the 屬性 tab up on body 396; `query` adds to the address. */
async function open({ query = '', ...size } = {}) {
  const p = await openPage({ chrome, url: `${base}/index.html?offscreen&manual&nomusic&scenefile=hall.scene${query}`, density: 2, draw: false, ...size });
  for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
  await p.line('deselect 396');
  await p.tap(378, 262); // a tap on it opens the tab
  await p.step(3);
  const lines = async () => (await p.state()).journal.filter((l) => !/^tick /.test(l));
  /** Taps a control where it is, scrolled into the list's view first; false: it is not on the page. */
  const tap = async (name) => {
    const at = await p.js(`(() => { const e = ${find(name)}; e.scrollIntoView({ block: 'nearest' }); const r = e.getBoundingClientRect(); return r.width ? [r.x + r.width / 2, r.y + r.height / 2] : null; })()`);
    if (at) await p.tap(...at);
    await p.step(3);
    return at !== null;
  };
  const fit = async (w, h) => { await p.resize(w, h); await p.js(`dispatchEvent(new Event('resize'))`); await p.sleep(60); await p.step(3); };
  return { ...p, tapAt: p.tap, tap, lines, fit };
}
const done = (name, p) => { for (const t of p.problems) check(`${name}: ${t}`, false); p.close(); };

async function taps() {
  const [page, plain] = await Promise.all([open(), open()]); // `plain` is never tapped below
  let seen = (await page.lines()).length, rows = 0, sent = 0, bad = 0;
  for (const row of readFileSync(new URL('tests/data/editor_props_taps.txt', root), 'utf8').split('\n')) {
    if (!row || row[0] === '#') continue;
    rows++;
    const typed = row[0] === '>', [name, want] = typed ? ['', row.slice(2)] : row.split(' =').map((t) => t.trim());
    if (typed) { await page.line(want); await page.step(3); } else await page.tap(name);
    if (!typed) await plain.step(); // a tap takes 29 frames and counts after the first, when the finger lifts
    if (want) { sent++; await plain.line(want); }
    await plain.step(typed ? 3 : 28);
    const all = await page.lines(), got = all.slice(seen).join(' | ');
    seen = all.length;
    const [a, b] = await Promise.all([page.state(), plain.state()]);
    if ((!typed && got !== want) || a.hash !== b.hash || a.refused) {
      check(`taps: row ${rows} \`${row}\``, false, `sent \`${got}\`, ${a.refused} refused, hash ${a.hash}, from the lines alone ${b.hash}`);
      if (++bad > 3) break;
    }
  }
  check(`taps: ${rows} rows, ${sent} lines, the scene hash after each as from the lines alone`, bad === 0, (await page.state()).hash);
  done('taps', page); done('taps', plain);
}

// What is wrong with the panel as it stands: a list of messages
const LAYOUT = `(() => {
  const root = document.querySelector('.props'), list = root.querySelector('.list'), bar = root.querySelector('.bar'), out = [];
  if (root.hidden) return ['the panel is not up'];
  const dp = parseFloat(getComputedStyle(root).getPropertyValue('--dp')), seen = (e) => e.getClientRects().length > 0;
  const name = (e) => (e.getAttribute('aria-label') || e.innerText || e.className).trim().replace(/\\s+/g, ' ');
  const all = root.getBoundingClientRect();
  if (all.left < -0.5 || all.top < -0.5 || all.right > innerWidth + 0.5 || all.bottom > innerHeight + 0.5) out.push('the panel leaves the window');
  if (list.scrollWidth > list.clientWidth) out.push('the list is wider than the panel');
  if (list.getBoundingClientRect().height < 2 * 56 * dp) out.push('under two rows of the list are in view: ' + Math.round(list.getBoundingClientRect().height / dp) + ' dp');
  if (list.getBoundingClientRect().bottom > bar.getBoundingClientRect().top + 0.5) out.push('the list runs under the bar');
  for (const part of [list, bar]) {
    const cs = [...part.querySelectorAll('button, .use > .cell, .now')].filter(seen).map((e) => ({ e, r: e.getBoundingClientRect() }));
    cs.forEach(({ e, r }, i) => {
      if (e.tagName === 'BUTTON' && (r.width < 48 * dp - 0.5 || r.height < 48 * dp - 0.5)) out.push(name(e) + ' is ' + Math.round(r.width / dp) + ' x ' + Math.round(r.height / dp) + ' dp');
      if (r.left < all.left - 0.5 || r.right > all.right + 0.5) out.push(name(e) + ' leaves the panel');
      for (const o of cs.slice(i + 1)) if (Math.min(r.right, o.r.right) - Math.max(r.left, o.r.left) > 0.5 && Math.min(r.bottom, o.r.bottom) - Math.max(r.top, o.r.top) > 0.5) out.push(name(e) + ' lies on ' + name(o.e));
    });
  }
  const words = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let t = words.nextNode(); t; t = words.nextNode()) {
    const box = t.parentElement;
    if (!t.data.trim() || !seen(box) || box.matches(CUT_OK)) continue;
    const range = document.createRange();
    range.selectNodeContents(t);
    const r = range.getBoundingClientRect(), b = (box.closest('button, .cell, .now') ?? box).getBoundingClientRect(), own = box.getBoundingClientRect();
    const right = getComputedStyle(box).overflow === 'hidden' ? own.right : b.right, w = parseFloat(box.style.getPropertyValue('--w'));
    const real = r.width / parseFloat(getComputedStyle(box).fontSize);
    if (w < real || w > real + 0.05) out.push('measured wrong: ' + t.data + ' is ' + real.toFixed(2) + ' font sizes wide, not ' + w);
    if (r.left < b.left - 0.5 || r.right > right + 0.5 || r.top < b.top - 0.5 || r.bottom > b.bottom + 0.5) out.push('cut: ' + t.data + ' (' + Math.round((r.right - right) / dp) + ' dp too wide, ' + Math.round((r.bottom - b.bottom) / dp) + ' too low)');
  }
  return out;
})()`;

// Corners, gaps, repeated controls and texts against the rules the module's pages follow (corners_module in tests/editor_layout.mojo)
const SHAPE = `(() => {
  const root = document.querySelector('.props'), out = [], dp = parseFloat(getComputedStyle(root).getPropertyValue('--dp'));
  const seen = (e) => e.getClientRects().length > 0, box = (e) => e.getBoundingClientRect(), acts = [...root.querySelectorAll('.acts button')].filter(seen);
  const round = [...root.querySelectorAll('*')].filter((e) => seen(e) && getComputedStyle(e).borderRadius !== '0px');
  for (const e of round) if (!acts.includes(e) || Math.abs(parseFloat(getComputedStyle(e).borderRadius) - 4 * dp) > 0.01) out.push('a corner of ' + getComputedStyle(e).borderRadius + ' on ' + (e.className || e.tagName));
  if (round.length !== acts.length) out.push(round.length + ' round boxes, ' + acts.length + ' buttons that do something');
  acts.slice(1).forEach((e, i) => { if (box(e).left - box(acts[i]).right < 6 * dp - 0.5) out.push('under 6 dp between ' + acts[i].innerText + ' and ' + e.innerText); });
  const [a, b] = [...root.querySelectorAll('.kind button')].map(box);
  if (Math.abs(a.width - b.width) > 0.5 || Math.abs(a.right - b.left) > 0.5) out.push('靜態 and 動態 are not two halves of one box');
  for (const n of ['減少', '增加']) { const k = root.querySelectorAll('[aria-label="' + n + '"]').length; if (k !== 1) out.push(k + ' buttons for ' + n); }
  for (const e of root.querySelectorAll('h2, h3, small, b, span, button')) if (seen(e) && !e.children.length && /[。，？！]|[\\u4e00-\\u9fff]{6}/.test(e.textContent)) out.push('a sentence: ' + e.textContent);
  return out;
})()`;

async function sizes() {
  const run = async (label, { mirror, list, ...page }) => {
    const p = await open(page);
    if (mirror) { // 更多 > 工具列放右邊
      const s = await p.state(), m = s.ui.rects.top[3];
      await p.tapAt((m[0] + m[2] / 2) / p.density, (m[1] + m[3] / 2) / p.density);
      const item = (await p.state()).ui.menu.find((r) => r[0] === '工具列放右邊')[1];
      await p.tapAt((item[0] + item[2] / 2) / p.density, (item[1] + item[3] / 2) / p.density);
    }
    for (const [w, h] of list) {
      await p.fit(w, h);
      const wrong = [];
      const look = async (what, cutOk = 'none-of-them') => { await p.step(3); for (const t of await p.js(LAYOUT.replace('CUT_OK', JSON.stringify(cutOk)))) wrong.push(`${what}: ${t}`); };
      await p.line('select 396');
      await look('one body');
      wrong.push(...await p.js(SHAPE));
      await p.line('select 395');
      await look('a static body');
      for (const h2 of [396, 397, 398]) await p.line(`select ${h2} add`);
      await look('four bodies');
      await p.line('select 396');
      await p.line('move_body 396 -1234.56 1234.56 -999.99');
      await p.line('material_new a-material-name-of-32-letters_ok pbr selection');
      await look('far away, a material name of 32 letters', '.use b');
      await p.line('material_new stone_floor_dark_wet pbr selection');
      await look('a material name of 20 letters');
      await p.line('undo');
      await p.line('undo');
      await p.line('undo');
      await p.line('play');
      await p.tap('y');
      await look('playing');
      await p.line('stop');
      check(`sizes: ${label}${w} x ${h}`, wrong.length === 0, wrong.slice(0, 6).join('; '));
      if (outDir) { await p.line('select 396'); await p.step(3); await p.shot(`${outDir}/panel_${label.replace(/\W+/g, '_')}${w}x${h}.png`); }
    }
    done(`sizes ${label}`, p);
  };
  await run('', { list: [[844, 390], [915, 412], [800, 360], [800, 280], [568, 320], [1280, 720]] });
  await run('tools at the right, ', { mirror: true, list: [[844, 390], [568, 320]] });
  await run('text at 130 %, ', { query: '&textscale=1.3', list: [[844, 390], [568, 320]] });
  await run('text at 200 %, ', { query: '&textscale=2', list: [[844, 390]] });
  await run('a font with wide digits, ', { style: '.props { font-family: "DejaVu Sans", monospace !important; }', query: '&textscale=1.3', density: 1, list: [[844, 390], [568, 320]] });
}

async function hands() {
  const p = await open();
  const journal = async () => (await p.lines()).length;
  const mid = (r) => [(r[0] + r[2] / 2) / p.density, (r[1] + r[3] / 2) / p.density];
  const over = async () => { // 更多 open; a point of the menu on the panel, one of the panel beside it, and what is under each
    await p.tapAt(...mid((await p.state()).ui.rects.top[3]));
    const { ui } = await p.state(), px = 1 / p.density, m = ui.rects.popup.map((v) => v * px), r = ui.rects.panel.map((v) => v * px);
    const on = [(Math.max(m[0], r[0]) + Math.min(m[0] + m[2], r[0] + r[2])) / 2, m[1] + 30];
    return { open: ui.pop !== 0, m, r, on, under: await p.js(`document.elementFromPoint(${on}).tagName`), up: await p.js(`getComputedStyle(document.querySelector('.props')).display !== 'none'`) };
  };
  let o = await over();
  check('menu: 更多 reaches over the panel, which stays up around it', o.open && o.m[0] + o.m[2] > o.r[0] + 20 && o.up && o.under === 'CANVAS', JSON.stringify(o));
  const clip = await p.js(`(() => { const c = getComputedStyle(document.querySelector('.props')).clipPath; return c; })()`);
  check('menu: the panel leaves it free, round corners too', /^path\(evenodd.* a /i.test(clip), clip.slice(0, 160));
  // a tap on + beside the menu
  const plus = await p.js(`(() => { const r = ${find('增加')}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const before = [await journal(), (await p.state()).hash];
  await p.tapAt(...plus);
  let s = await p.state();
  check('menu: a tap on + closes it and presses nothing', s.ui.pop === 0 && (await journal()) === before[0] && s.hash === before[1], `menu ${s.ui.pop}, ${(await journal()) - before[0]} new lines`);
  await p.tapAt(...plus);
  check('menu: the next tap on + counts', (await journal()) === before[0] + 1, String((await p.lines()).slice(-1)));
  // Ctrl+Z after a tap on the panel
  for (const [type, key, code, vk, modifiers] of [['rawKeyDown', 'Control', 'ControlLeft', 17, 2], ['rawKeyDown', 'z', 'KeyZ', 90, 2], ['keyUp', 'z', 'KeyZ', 90, 2], ['keyUp', 'Control', 'ControlLeft', 17, 0]]) {
    await p.send('Input.dispatchKeyEvent', { type, key, code, windowsVirtualKeyCode: vk, modifiers });
    await p.step(2);
  }
  check('keys: Ctrl+Z after a tap on the panel takes it back', (await p.state()).hash === before[1]);
  // a finger that drags over the cells scrolls the list and chooses nothing
  const top = () => p.js(`document.querySelector('.props .list').scrollTop`), chosen = () => p.js(`document.querySelector('.props .cell.on small').textContent`);
  const [t0, c0, n0] = [await top(), await chosen(), await journal()];
  await p.drag([o.r[0] + 60, 230], [o.r[0] + 60, 90]);
  check('scrolling: a finger from cell to cell scrolls', (await top()) > t0 + 60 && (await chosen()) === c0 && (await journal()) === n0, `${t0} to ${await top()} px, chosen ${await chosen()}`);
  // a thumb rolls while it taps: what counts is where it lifts
  await p.js(`document.querySelector('.props .list').scrollTop = 0`);
  const at = (name) => p.js(`(() => { const r = ${find(name)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const roll = async ([x, y], dx, dy) => { await p.drag([x - dx / 2, y - dy / 2], [x + dx / 2, y + dy / 2], 5); return (await journal()) - n1; };
  let n1 = await journal();
  const rolled = [await roll(plus, 24, 0), await roll(plus, 0, 24), await roll([plus[0] - 60, plus[1]], 120, 0)];
  check('fingers: rolling 24 px on + is a tap, sliding onto it or off it is none', `${rolled}` === '1,2,2', `lines after each: ${rolled}`);
  await p.tap('x');
  await roll(await at('y'), 24, 0);
  const y = await chosen();
  await roll(await at('z'), 0, -12);
  check('fingers: rolling sideways on a value chooses it, 12 px up the list does not', y === 'y' && (await chosen()) === 'y', `${y}, then ${await chosen()}`);
  n1 = await journal();
  await p.touch('touchStart', [[300, 200, 1]]);
  await p.step();
  for (let i = 0; i < 3; i++) for (const type of ['touchStart', 'touchEnd']) { await p.touch(type, [[...plus, 2]]); await p.step(2); }
  const nudges = (await p.lines()).slice(n1);
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: three taps on + count while another finger rests on the scene', `${nudges}` === 'nudge_body y 0.50,nudge_body y 0.50,nudge_body y 0.50', `${nudges}`);
  await p.line('select 396'); // the other finger tapped a body
  await p.step(3);
  await p.touch('touchStart', [plus]);
  await p.line('deselect'); // the tab closes under the finger
  await p.step(3);
  const gone = await p.js(`document.querySelector('.props').hidden`);
  n1 = await journal();
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: a tab that closes under one takes no tap', gone && (await journal()) === n1, `${(await journal()) - n1} new lines, closed ${gone}`);
  await p.line('select 396');
  await p.step(3);
  // a pressed button shows it, under a finger and under a mouse
  const back = (name) => p.js(`getComputedStyle(${find(name)}).backgroundImage`);
  const rest = await back('增加');
  await p.touch('touchStart', [plus]);
  const held = await back('增加');
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: + is lighter while a finger is on it', rest === 'none' && held !== 'none' && (await back('增加')) === 'none', `${rest}, ${held}, ${await back('增加')}`);
  // what cannot be changed while playing looks so
  const looks = () => p.js(`(() => ({ kind: getComputedStyle(${find('動態')}).color, mass: ${find('質量')}.disabled, red: ${find('紅')}.disabled, x: ${find('x')}.disabled }))()`);
  await p.line('select 396');
  await p.step(3);
  const edit = await looks();
  await p.line('play');
  await p.step(3);
  const play = await looks();
  await p.line('stop');
  await p.step(3);
  check('playing: 動態, 質量 and the material are dimmed, x is not', edit.kind !== play.kind && play.mass && play.red && !play.x && !edit.mass && !edit.red, JSON.stringify([edit, play]));
  // a selection box dragged over the panel is part of the scene: it stays under the tabs and the panel
  const beside = [o.r[0] + 230, 20], clean = await p.pixel(...beside);
  await p.tapAt(...mid((await p.state()).ui.rects.rail[2])); // 框選
  await p.touch('touchStart', [[250, 200]]);
  await p.step();
  for (const x of [300, 500, 760]) { await p.touch('touchMove', [[x, x > 500 ? 10 : 150]]); await p.sleep(250); await p.step(3); } // Chrome holds moves back up to 200 ms
  const [boxed, box] = [await p.pixel(...beside), (await p.state()).ui.box];
  await p.touch('touchMove', [[250, 200]]);
  await p.touch('touchEnd', []);
  await p.step(25);
  await p.tapAt(...mid((await p.state()).ui.rects.rail[0]));
  const solid = await p.js(`getComputedStyle(document.querySelector('.props')).backgroundColor`);
  check('box: 框選 dragged over the panel stays under it', box && `${boxed}` === `${clean}` && /^rgb\(/.test(solid), `${clean}, ${boxed}, box ${box}, panel ${solid}`);
  // ms per frame with every body selected: laying the tab out in the module is gone, asking and updating is what is left
  await p.js(`(() => { for (const h of game.state().bodies) game.console('select ' + h + ' add'); })()`);
  await p.step(3);
  await p.send('Performance.enable', { timeDomain: 'threadTicks' }); // the page's own CPU time, whatever else the machine does
  const busy = async () => (await p.send('Performance.getMetrics')).metrics.find((m) => m.name === 'TaskDuration').value * 1000;
  const t = await busy();
  await p.js(`(() => { for (let i = 0; i < 500; i++) window.shell.panel.poll(); })()`);
  const ms = (await busy() - t) / 500;
  check('cost: the panel takes at most 0.5 ms per frame with every body selected', ms > 0 && ms <= 0.5, `${ms.toFixed(3)} ms, ${(await p.state()).selection.length} bodies`);
  // a long session: more taps than the shell's console keeps lines (4096, game/console.mojo)
  await p.line('select 396');
  await p.step(3);
  const many = await p.js(`(() => { const [less, more] = [${find('減少')}, ${find('增加')}]; for (let i = 0; i < 4200; i++) { (i % 2 ? less : more).click(); if (i % 50 === 49) game.step(1, false); } return game.state().journal.length; })()`);
  n1 = await journal();
  await p.tapAt(...plus);
  check('long: a tap on + counts after 4200 others', many > 4200 && (await journal()) === n1 + 1, `${many} lines, then ${(await journal()) - n1} more`);
  done('hands', p);
}

async function glide() { // the list as a phone's browser scrolls it
  const p = await open({ phone: true });
  const journal = async () => (await p.lines()).length, chosen = () => p.js(`document.querySelector('.props .cell.on small').textContent`);
  const list = `document.querySelector('.props .list')`, top = () => p.js(`${list}.scrollTop`), rewind = async () => { await p.js(`${list}.scrollTop = 0`); await p.sleep(150); };
  const box = await p.js(`(() => { const r = ${list}.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; })()`), x = box[0] + box[2] / 2;
  await p.js(`addEventListener('pointerdown', (e) => { window.under = e.target.closest('.list button')?.innerText.replace(/\\s+/g, ' ') ?? ''; }, true)`);
  const flick = async () => { // 128 px up in 128 ms: the list goes on after the finger has left
    const start = Date.now(), from = box[1] + box[3] - 20;
    await p.touch('touchStart', [[x, from, 1]], start / 1000);
    for (let i = 1; i <= 8; i++) { await p.touch('touchMove', [[x, from - 16 * i, 1]], start / 1000 + i * 0.016); await p.sleep(Math.max(0, start + i * 16 - Date.now())); }
    await p.touch('touchEnd', [], start / 1000 + 0.13);
  };
  const press = async (at) => { await p.touch('touchStart', [[...at, 1]], Date.now() / 1000); await p.sleep(60); await p.touch('touchEnd', [], Date.now() / 1000); await p.sleep(200); await p.step(3); };
  await flick();
  await p.sleep(2500);
  const free = await top(), hit = [];
  let stops = 0;
  for (let i = 0; i < 24 && stops < 6; i++) { // on a slow machine many fingers come too late or land beside a button
    const wait = 60 + 30 * (i % 8);
    await rewind();
    const [n, c] = [await journal(), await chosen()];
    await flick();
    await p.sleep(wait);
    await press([box[0] + box[2] * [0.17, 0.5, 0.83][i % 3], box[1] + box[3] * [0.3, 0.6][i % 2]]);
    const under = await p.js('window.under');
    if (!under || (await top()) > free - 20) continue; // on no button, or the list had stopped by itself
    stops++;
    const got = (await p.lines()).slice(n);
    if (got.length || (await chosen()) !== c) hit.push(`${under}: ${got.join(', ') || 'chosen'}`);
    for (let k = 0; k < got.length; k++) await p.line('undo');
    await p.step(3);
  }
  check('glide: a finger that stops the moving list presses nothing', stops >= 3 && hit.length === 0, `the list goes ${Math.round(free)} px by itself, ${stops} stops on a button, pressed ${JSON.stringify(hit)}`);
  await rewind();
  await p.tap('y');
  await p.tap('x');
  const at = (name) => p.js(`(() => { const r = ${find(name)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  await flick();
  await p.sleep(120);
  await press([x, box[1] + box[3] / 2]);
  await p.js(`${find('摩擦')}.scrollIntoView({ block: 'center' })`);
  await p.sleep(50);
  await press(await at('摩擦'));
  check('glide: the next tap counts', (await chosen()) === '摩擦', await chosen());
  await rewind();
  await p.tap('y');
  const from = await at('摩擦'), to = await at('z');
  await p.touch('touchStart', [[...from, 1]]);
  for (let i = 1; i <= 5; i++) await p.touch('touchMove', [[from[0], from[1] + 10 * i, 1]]); // the list is at its top: nothing moves
  await p.touch('touchEnd', []);
  await press(to);
  check('glide: a tap right after a pull at the end of the list counts', (await chosen()) === 'z', await chosen());
  // one thumb turns the camera, the other pulls the list: the browser scrolls for neither
  await rewind();
  const [n, c] = [await journal(), await chosen()], y = box[1] + box[3] - 20;
  await p.touch('touchStart', [[250, 330, 1]]);
  await p.step();
  for (let i = 1; i <= 5; i++) { await p.touch('touchMove', [[250 + 12 * i, 330, 1]]); await p.step(); }
  const pulled = [];
  for (const finger of [2, 3]) {
    await p.touch('touchStart', [[310, 330, 1], [x, y, finger]]);
    for (let i = 1; i <= 10; i++) { await p.touch('touchMove', [[310, 330, 1], [x, y - 10 * i, finger]]); await p.sleep(20); }
    await p.sleep(250);
    pulled.push(Math.round(await top()));
    await p.touch('touchEnd', [[x, y - 100, finger]]);
    await p.step(3);
  }
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: the list follows one while another turns the camera, and nothing is pressed', Math.abs(pulled[0] - 100) <= 10 && pulled[1] > pulled[0] && (await journal()) === n && (await chosen()) === c, `100 px, then 100 px: the list at ${pulled}, ${(await journal()) - n} new lines, chosen ${await chosen()}`);
  // the row a finger is on stays there when what is under it comes and goes
  const moved = [];
  for (const [how, back] of [['新增', () => p.tap('新增')], ['undo', () => p.line('undo')]]) {
    await p.line('material_new mat1 pbr selection');
    await p.step(3);
    await p.js(`${find('下一個材質')}.scrollIntoView({ block: 'center' })`);
    await p.tap('刪除');
    const y0 = (await at('下一個材質'))[1];
    await back();
    await p.step(3);
    await p.sleep(100);
    moved.push(`${how} ${Math.round((await at('下一個材質'))[1] - y0)}`);
  }
  check('glide: the list stays where it is when a material comes back', moved.every((t) => / 0$/.test(t)), moved.join(', '));
  done('glide', p);
}

async function mouse() { // a computer's browser: a mouse, no touch screen
  const p = await open({ mouse: true, density: 1 });
  await p.fit(1280, 720);
  const journal = async () => (await p.lines()).length, move = async (x, y) => { await p.point('mouseMoved', x, y); await p.step(2); };
  const at = (name) => p.js(`(() => { const r = ${find(name)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const [plus, x] = [await at('增加'), await at('x')], wrong = [...await p.js(LAYOUT.replace('CUT_OK', '"none-of-them"')), ...await p.js(SHAPE)];
  check('mouse: 1280 x 720', wrong.length === 0, wrong.slice(0, 6).join('; '));
  // from a tab (the module's) onto the panel (the page's): the tab is no longer under it
  const tab = (await p.state()).ui.rects.tabs[1].map((v) => v / p.density), corner = [tab[0] + 4, tab[1] + 6];
  await move(300, 200);
  const plain = await p.pixel(...corner);
  await move(tab[0] + tab[2] / 2, tab[1] + tab[3] / 2);
  const under = await p.pixel(...corner);
  await move(...x);
  const left = await p.pixel(...corner);
  check('mouse: a tab is lit under it, and not once it is on the panel', `${under}` !== `${plain}` && `${left}` === `${plain}`, `${plain}, ${under}, ${left}`);
  // what counts as a click on +
  const back = () => p.js(`getComputedStyle(${find('增加')}).backgroundImage`);
  const looks = [await back()], n = await journal(), lines = [];
  await move(...plus);
  looks.push(await back());
  for (const [to, more] of [[plus], [[plus[0] - 200, plus[1]]], [plus, { button: 'right' }]]) { // lifted on it, beside it, the other button
    await p.point('mousePressed', ...plus, more);
    await p.step(2);
    looks.push(await back());
    await p.point('mouseMoved', ...to, more);
    await p.point('mouseReleased', ...to, more);
    await p.step(25);
    lines.push((await journal()) - n);
  }
  check('mouse: + is lit under it and lighter while pressed', looks[0] === 'none' && new Set(looks.slice(0, 3)).size === 3, looks.slice(0, 3).join(', '));
  check('mouse: a click on + counts, one that ends beside it or with the other button does not', `${lines}` === '1,1,1', `lines after each: ${lines}`);
  // the list
  const top = () => p.js(`document.querySelector('.props .list').scrollTop`), wide = await p.js(`(() => { const l = document.querySelector('.props .list'); return l.offsetWidth - l.clientWidth; })()`);
  await p.fit(1280, 360);
  await p.point('mouseWheel', ...await at('x'), { deltaX: 0, deltaY: 100 });
  await p.sleep(300);
  check('mouse: the list has a scroll bar and the wheel scrolls it', wide >= 4 && (await top()) > 40, `${wide} px wide, at ${await top()} px`);
  if (outDir) await p.shot(`${outDir}/panel_mouse.png`);
  // screens of the shell's own lie over everything: its console over the window's top, photo mode over all of it
  await p.fit(1280, 720);
  const key = async (name, code, vk) => {
    for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, key: name, code, windowsVirtualKeyCode: vk, ...(type === 'keyDown' && name.length === 1 ? { text: name } : {}) }); await p.step(2); }
  };
  const over = (px, py) => p.js(`(() => { const e = document.elementFromPoint(${px}, ${py}); return (e.closest('button') ?? e).tagName; })()`), title = await p.js(`(() => { const r = document.querySelector('.props h2').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const seen = [await over(...title)];
  await key('`', 'Backquote', 192);
  for (let i = 0; i < 4; i++) { for (const c of 'tick') await key(c, `Key${c.toUpperCase()}`, c.toUpperCase().charCodeAt(0)); await key('Enter', 'Enter', 13); } // each leaves lines in it
  seen.push(await over(...title), await over(...plus));
  await key('`', 'Backquote', 192);
  seen.push(await over(...title));
  check('screens: the console shows over the panel, the rest of the panel stays', seen[0] !== 'CANVAS' && seen[1] === 'CANVAS' && seen[2] === 'BUTTON' && seen[3] === seen[0], `at the title, with the console open, at +, closed again: ${seen}`);
  const hidden = () => p.js(`document.querySelector('.props').hidden`), photo = [await hidden()];
  await key('F9', 'F9', 120);
  photo.push(await hidden());
  await key('F9', 'F9', 120);
  photo.push(await hidden());
  check('screens: photo mode hides the panel', `${photo}` === 'false,true,false', `${photo}`);
  // what a screen reader is told, and a high-contrast theme
  const told = await p.js(`(() => { const on = (e) => e.getAttribute('aria-pressed'), cells = [...document.querySelectorAll('.props .list button.cell')];
    return { chosen: cells.filter((e) => on(e) === 'true').map((e) => e.innerText.replace(/\\s+/g, ' ')), not: cells.filter((e) => on(e) === 'false').length, kind: [...document.querySelectorAll('.props .kind button')].map(on), material: ${find('材質種類')}.ariaLabel }; })()`);
  check('told: which value is chosen, 靜態 or 動態, what the kind button is for', told.chosen.length === 1 && told.not === CELLS.length - 1 && `${told.kind}` === 'false,true' && /^材質種類 /.test(told.material), JSON.stringify(told));
  await p.send('Emulation.setEmulatedMedia', { features: [{ name: 'forced-colors', value: 'active' }] });
  const [on, off] = await p.js(`['x', 'y'].map((n, i) => getComputedStyle(document.querySelectorAll('.props .list button.cell')[i]).borderColor)`);
  check('forced colours: the chosen value still looks different', on !== off, `${on}, ${off}`);
  done('mouse', p);
}

async function broken() {
  await Promise.all(['panel.mjs', 'panel.css'].map(async (file) => {
    const p = await openPage({ chrome, url: `${base}/index.html?offscreen&nomusic`, block: [`*${file}`] });
    const text = await p.js(`(() => { const s = document.getElementById('splash'); return s && !s.classList.contains('gone') ? s.innerText : ''; })()`);
    check(`broken: without ${file} the page says so`, text.includes(file), text.slice(0, 120));
    p.close();
  }));
}

const parts = { taps, sizes, hands, glide, mouse, broken };
await Promise.all(Object.entries(parts).map(([name, run]) => run().catch((e) => check(`${name}: ${e.message}`, false))));
console.log(`editor_panel_check: ${failed} failed`);
process.exit(failed ? 1 : 0);
