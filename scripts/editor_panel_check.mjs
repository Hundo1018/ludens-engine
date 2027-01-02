// The parts of the editor that the page draws in HTML (editor/web/panel.mjs, docs/editor-web.md): the bars, and the 屬性,
// 物件 and 素材 tabs. Used with real touches and keys in headless Chrome on the hall of 413 bodies.
//
//   node scripts/editor_panel_check.mjs <chrome> <base url of build/editor-web> [<out-dir for pictures>]
//
// Exit 0 = every check passed. The parts run side by side, each in its own Chrome; PARTS=bars,sizes runs only those:
//   taps    every row of tests/data/editor_props_taps.txt: the tap sends that row's lines and no others. A second page gets
//           only the lines, and its scene hash is the same after every row
//   handles the arrows, rings and cubes in the scene, dragged by real fingers
//   numbers the value between - and + typed: numbers, what is none, what is out of range, taps meanwhile
//   bars    every step of tests/data/editor_bars_taps.txt, recorded when the module still drew the bars, changes the same
//   sizes   window sizes from 568 x 320 up, the tools at the right, a camera cut-out, larger text, a wider font, long names and
//           numbers: each control is at least 48 dp, inside the window or the panel and on no other; no name or number is cut.
//           Corners, gaps and texts follow the rules at the top of editor/web/panel.css
//   colour  the colour picker of a material: fingers on its square and strip, a cancelled one, one that is undone under, a typed
//           number, the arrow keys, large text and low windows, closed by play
//   hands   a menu over the panel, fingers that roll, scroll or come in twos, Ctrl+Z after a tap, what is off while playing,
//           the scene's selection box, ms per frame, 4200 taps in one session
//   tools   the same for the bars: fingers that slide off one, onto one or from one into the scene, two hands, a button that
//           is another one by the time the finger lifts, what is off, what a screen reader is told, ms per frame while playing
//   frames  what one press opens and closes comes and goes in one frame
//   glide   the list after a flick: a finger that stops it presses nothing. Pulled while another finger turns the camera.
//           It stays put when a material comes back
//   mouse_scene  the mouse on the scene (a click, a drag, a click beside a menu), Tab, Space and Enter on the buttons
//   mouse   the same page on a computer: what it lights, what counts as a click, the scroll bar, the shell's own screens over
//           the panel (console, photo mode, licences, consent), what a screen reader is told, forced colours
//   broken  a script or style sheet of the panel that does not load: the page says so
// A ludens-core whose physics changed gives other hashes while playing: RECORD=1 PARTS=menus,pages writes what those steps
// change now into their files in tests/data, for a person to read as a diff, instead of failing.
// 物件 and 素材: lists, rows, typing, held, told and fits, in editor_panel_lists.mjs
// 更多, the menus of the scene, 保留 / 捨棄 and the timeline: menus, held_menus, menu_windows, full_menus and told_menus, in editor_panel_menus.mjs
// 路徑 and 節點圖: graph_taps, plot, many_nodes, told_graph and graph_windows, in editor_panel_graph.mjs
// what lies on what, and behind a menu: clear and behind, in editor_panel_look.mjs
// 顯示與鎖定, 問題, 合併, 效能 and 說明: pages, many, rests, heat, told_pages and side_windows, in editor_panel_side.mjs
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';
import { TOUCHED, listParts } from './editor_panel_lists.mjs';
import { sheetParts } from './editor_panel_sheets.mjs';
import { graphParts } from './editor_panel_graph.mjs';
import { lookParts } from './editor_panel_look.mjs';
import { menuParts } from './editor_panel_menus.mjs';
import { sideParts } from './editor_panel_side.mjs';
import { tableParts } from './editor_panel_tables.mjs';

const [chrome, base, outDir] = process.argv.slice(2);
if (outDir) mkdirSync(outDir, { recursive: true });
const root = new URL('..', import.meta.url);
let failed = 0;
const check = (name, ok, detail = '') => { if (!ok) failed++; console.log(`  [${ok ? 'PASS' : 'FAIL'}] ${name}${detail !== '' ? ` (${detail})` : ''}`); };

/** With RECORD=1, puts `text` in line `line` of tests/data/`name` and returns true. */
function record(name, line, text) {
  if (!process.env.RECORD) return false;
  const file = new URL(`tests/data/${name}`, root), rows = readFileSync(file, 'utf8').split('\n');
  console.log(`  [RECORD] ${name}:${line + 1}: ${rows[line]}  ->  ${text}`);
  rows[line] = text.trimEnd();
  writeFileSync(file, rows.join('\n'));
  return true;
}

// a control's name in the table and in the messages below -> where it is
const CELLS = ['x', 'y', 'z', '質量', '摩擦', '彈性', '重力', '線性阻尼', '角阻尼', '紅', '綠', '藍', '粗糙度', '金屬度', '貼圖層'];
const OTHERS = { 減少: '.bar .sq:first-child', 增加: '.bar .now + .sq', 步距: '.bar .step', 靜態: '.kind button:first-child', 動態: '.kind button:last-child',
  上一個材質: '.use .sq:first-child', 下一個材質: '.use .sq:last-child', 新增: '.acts button:nth-child(1)', 材質種類: '.acts button:nth-child(2)', 刪除: '.acts button:nth-child(3)' };
// a button of the bars, by the name a person sees, or where only an icon shows the one a screen reader says; the text of the
// status chip changes: `status`
const button = (bar, name) => `[...document.querySelectorAll('.${bar} button')].find((b) => b.getClientRects().length && ${name === 'status' ? "b.classList.contains('chip')" : `(b.textContent || b.getAttribute('aria-label')) === ${JSON.stringify(name)}`})`;
const find = (name) => (CELLS.includes(name) ? `[...document.querySelectorAll('.props .list button.cell:not(.wide)')][${CELLS.indexOf(name)}]` : `document.querySelector('.props ${OTHERS[name]}')`);

const BODY = [378, 262]; // where body 396 is, in a window of 844 x 390

/** The hall with the 屬性 tab up on body 396; `query` adds to the address, `scene` is a file that starts with the hall's bodies. */
async function open({ query = '', scene = 'hall.scene', ...size } = {}) {
  const p = await openPage({ chrome, url: `${base}/index.html?offscreen&manual&nomusic&scenefile=${scene}${query}`, density: 2, draw: false, ...size });
  for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
  await p.line('deselect 396');
  await p.tap(...BODY); // opens the tab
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

const BARS = ['tools', 'top', 'tabs', 'close', 'shapes'];
const KEYS = ['tool', 'asset', 'panel', 'tab', 'mirror', 'strip', 'strip_hidden', 'frozen', 'filter_open', 'heat_open', 'help_open', 'merge_open', 'graph_open', 'sheet_open', 'table_open',
  'check_open', 'table_mode', 'sheet_mode', 'sheet_doc', 'sheet_lines', 'dialogue_lines', 'graph_mode', 'graph_nodes', 'graph_edges', 'pop']; // of state().ui
/** What a step changed, as tests/data/editor_bars_taps.txt writes it; `a`, `b`: state() before and after. `more`: other values of
 *  a state, beside these or in place of them. */
function changes(a, b, more = () => ({})) {
  const values = (s) => ({ playing: s.playing, undo: s.can_undo, redo: s.can_redo, sel: s.selection.length, ...Object.fromEntries(KEYS.map((k) => [k, s.ui[k]])), ...more(s) });
  const was = values(a), is = values(b), lines = (s) => s.journal.filter((l) => !/^tick /.test(l)), out = Object.keys(is).filter((k) => was[k] !== is[k]).map((k) => `${k} ${is[k]}`);
  out.push(...lines(b).slice(lines(a).length).map((l) => `"${l}"`));
  if (JSON.stringify(a.ui.clicks) !== JSON.stringify(b.ui.clicks)) out.push(`(${b.ui.clicks.at(-1)})`);
  if (!b.playing && a.hash !== b.hash) out.push(`#${b.hash.slice(-6)}`);
  if (a.refused !== b.refused) out.push(`REFUSED ${b.messages.at(-1)}`);
  return out.join(', ');
}

async function bars() {
  const p = await open();
  let was = await p.state(), rows = 0, bad = 0;
  for (const row of readFileSync(new URL('tests/data/editor_bars_taps.txt', root), 'utf8').split('\n')) {
    if (!row || row[0] === '#') continue;
    rows++;
    const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' ');
    let at = null; // where the tap goes; null for a step without one
    if (BARS.includes(verb)) at = await p.js(`(() => { const r = ${button(verb, what)}?.getBoundingClientRect(); return r ? [r.x + r.width / 2, r.y + r.height / 2] : false; })()`);
    else if (verb === 'menu') at = await p.item(what);
    else if (verb === 'row' || verb === 'graph_rows') at = await p.js(`(() => { const r = [...document.querySelectorAll('.page .row > button, .page .cards button')].filter((e) => e.getClientRects().length)[${what}].getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
    else if (verb === 'scene') at = rest.map(Number);
    else if (verb === 'size') await p.fit(...rest.map(Number));
    else if (verb === '>') await p.line(what);
    else if (verb === 'wait-pick') await p.js(`window.showOpenFilePicker = () => new Promise((_, no) => { window.cancelPick = () => no(new DOMException('', 'AbortError')); }); 1`);
    else if (verb === 'cancel-pick') { await p.js('window.cancelPick(); 1'); await p.sleep(50); }
    if (at) await p.tapAt(...at);
    await p.step(3);
    const is = await p.state(), got = at === false ? 'no such button' : changes(was, is);
    was = is;
    if (got !== want) {
      check(`bars: row ${rows} \`${step}\``, false, `${got}, not ${want}`);
      if (++bad > 3) break; // one that went wrong takes the next ones with it
    }
  }
  check(`bars: ${rows} steps change what they changed when the module drew the bars`, bad === 0, was.hash);
  done('bars', p);
}

// Work that has nothing to do with the editor: the CPU time it takes says how fast the machine is. It takes PACE_MS on the one
// that the limits were set on; the machines that run this in CI are up to 1.7 times slower, and differ from one run to the next.
const PACE = `const o = JSON.parse(window.paceText); let n = 0; for (const r of o) for (const k in r) n += r[k].length ?? r[k]; if (JSON.stringify(o).length + n < 0) throw 0;`;
const PACE_MS = 0.06;

/** A function that gives the page's own CPU ms for one run of its argument (JavaScript), the mean of `runs`. */
async function stopwatch(p) {
  await p.send('Performance.enable', { timeDomain: 'threadTicks' });
  await p.js(`window.paceText = JSON.stringify(Array.from({ length: 120 }, (_, i) => ({ id: i, name: 'body ' + i, rect: [i, 2 * i, 3.5, 4.25], on: 1 }))); 0`);
  const busy = async () => (await p.send('Performance.getMetrics')).metrics.find((m) => m.name === 'TaskDuration').value * 1000;
  return async (code, runs = 250) => { const t = await busy(); await p.js(`(() => { for (let i = 0; i < ${runs}; i++) { ${code} } })()`); return (await busy() - t) / runs; };
}

/** The page's own CPU ms for one run of `body` (JavaScript), whatever else the machine does, as on the machine that the limits
 *  were set on: on a slower one (PACE takes longer) it counts for as much less. Chrome runs a new wasm module 3 to 4 times
 *  slower until it has optimized what is called often, and on a busy machine that takes a while: up to 40 batches of 250 runs,
 *  until one costs at most `limit`; else the least. */
async function cost(p, body, limit) {
  const batch = await stopwatch(p);
  let least = Infinity, pace = Infinity;
  const ms = () => (pace < Infinity ? least / Math.max(1, pace / PACE_MS) : Infinity);
  for (let k = 0; k < 40 && ms() > limit; k++) {
    if (k) await p.sleep(250);
    pace = Math.min(pace, await batch(PACE));
    least = Math.min(least, await batch(body));
  }
  console.log(`  cost: ${least.toFixed(3)} ms here, the pace ${(pace / PACE_MS).toFixed(2)} (${pace.toFixed(3)} ms)`);
  return ms();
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
  const typed = bar.querySelector('input');
  if (typed.scrollWidth > typed.clientWidth) out.push('cut: ' + typed.value + ' in its field');
  if (typed.clientWidth < 48 * dp || typed.clientHeight < 48 * dp) out.push('the field is ' + Math.round(typed.clientWidth / dp) + ' x ' + Math.round(typed.clientHeight / dp) + ' dp');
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

// Corners, gaps, repeated controls and texts against the rules at the top of editor/web/panel.css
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

// The same two for the bars, in one
const BARS_LAYOUT = `(() => {
  const root = document.querySelector('.panel'), out = [], dp = parseFloat(getComputedStyle(root).getPropertyValue('--dp'));
  const seen = (e) => e.getClientRects().length > 0, box = (e) => e.getBoundingClientRect(), props = root.querySelector('.props');
  const all = [...root.querySelectorAll('.buttons button')].filter(seen).map((e) => ({ e, r: box(e), n: e.getAttribute('aria-label') ?? e.textContent }));
  const meet = (a, b) => Math.min(a.right, b.right) - Math.max(a.left, b.left) > 0.5 && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > 0.5;
  if (!all.some(({ n }) => n === '試玩' || n === '停止')) out.push('no 試玩');
  all.forEach(({ e, r, n }, i) => {
    if (r.width < 48 * dp - 0.5 || r.height < 48 * dp - 0.5) out.push(n + ' is ' + Math.round(r.width / dp) + ' x ' + Math.round(r.height / dp) + ' dp');
    if (r.left < -0.5 || r.top < -0.5 || r.right > innerWidth + 0.5 || r.bottom > innerHeight + 0.5) out.push(n + ' leaves the window');
    for (const o of all.slice(i + 1)) if (meet(r, o.r)) out.push(n + ' lies on ' + o.n);
    if (seen(props) && meet(r, box(props))) out.push(n + ' lies on the panel');
    const on = document.elementFromPoint((r.left + r.right) / 2, (r.top + r.bottom) / 2);
    if (e.disabled ? on?.tagName !== 'CANVAS' : on?.closest('button') !== e) out.push(n + ' is covered'); // one that is off lets the finger through
    if (!e.querySelector('svg')?.childElementCount) out.push(n + ' has no icon');
    const cut = SAFE, icon = box(e.querySelector('svg')), word = e.querySelector('span'), corner = getComputedStyle(e).borderRadius;
    if (icon.left < cut[0] || icon.right > innerWidth - cut[2] || icon.bottom > innerHeight - cut[3]) out.push('the icon of ' + n + ' is behind the cut-out');
    if (corner !== (/^(primary|stop)$/.test(e.dataset.tone) ? 4 * dp + 'px' : '0px')) out.push(n + ' has a corner of ' + corner);
    for (const line of [...e.querySelectorAll('i')].filter(seen).map(box)) // one at each side of the status, as high up as its icon
      if (line.height < 16 * dp || Math.abs(line.top + line.bottom - icon.top - icon.bottom) > 2 * dp) out.push('a line beside ' + n + ' goes from ' + Math.round(line.top / dp) + ' to ' + Math.round(line.bottom / dp) + ' dp');
    if (!word) return;
    const range = document.createRange();
    range.selectNodeContents(word);
    const w = box(range), size = parseFloat(getComputedStyle(word).fontSize) / dp;
    if (w.left < r.left + 0.5 || w.right > r.right - 0.5 || w.bottom > r.bottom + 0.5 || meet(w, icon)) out.push('cut: ' + n);
    if (size < 11) out.push(n + ' is written in ' + size.toFixed(1) + ' dp');
    if (/[。，？！]|[\\u4e00-\\u9fff]{6}/.test(n)) out.push('a sentence: ' + n);
  });
  return out;
})()`;

// The windows that the panel is looked at in: how a message begins, what differs, the sizes
// This one is also what the machines of CI show Latin text in.
const WIDE = '.panel { font-family: "DejaVu Sans", monospace !important; }';
const WINDOWS = [
  ['', {}, [[844, 390], [915, 412], [800, 360], [800, 280], [568, 320], [1280, 720]]],
  ['tools at the right, ', { mirror: true }, [[844, 390], [568, 320]]],
  ['a camera cut-out at both sides, ', { safe: [47, 0, 47, 21] }, [[844, 390], [780, 360]]],
  ['text at 130 %, ', { query: '&textscale=1.3' }, [[844, 390], [568, 320]]],
  ['text at 200 %, ', { style: WIDE, query: '&textscale=2' }, [[844, 390], [915, 412], [800, 360]]],
  ['a font with wide digits, ', { style: WIDE, query: '&textscale=1.3', density: 1 }, [[844, 390], [568, 320]]],
  ['a mouse, ', { mouse: true }, [[844, 390], [1280, 720]]],
].filter((_, i) => !process.env.WINDOWS || process.env.WINDOWS.split(',').includes(String(i)));

/** `look(p, label, w, h, safe)` in each of them; `more`: what else the pages are opened with. */
async function eachWindow(part, look, more = {}) {
  for (const [label, { mirror, safe = [0, 0, 0, 0], ...page }, list] of WINDOWS) {
    const p = await open({ ...page, ...more, query: `${page.query ?? ''}&safe=${safe}` });
    if (mirror) { // 更多 > 工具列放右邊
      const s = await p.state(), m = s.ui.rects.top[3];
      await p.tapAt((m[0] + m[2] / 2) / p.density, (m[1] + m[3] / 2) / p.density);
      await p.tapAt(...await p.item('工具列放右邊'));
    }
    for (const [w, h] of list) {
      await p.fit(w, h);
      await look(p, label, w, h, safe);
    }
    done(`${part} ${label}`, p);
  }
}

async function sizes() {
  await eachWindow('sizes', async (p, label, w, h, safe) => {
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
    // the bars, in every state that has other buttons
    const odd = [];
    let count = 0;
    const bars = async (what, ...lines) => {
      for (const l of lines) { await p.js(`game.pageLine(${JSON.stringify(l)})`); await p.step(3); }
      for (const t of await p.js(BARS_LAYOUT.replace('SAFE', JSON.stringify(safe)))) odd.push(`${what}: ${t}`);
      count++;
    };
    await bars('屬性', 'select 396');
    await bars('顯示與鎖定', 'press filter');
    await bars('問題', 'press checks');
    await bars('playing with a panel', 'press play');
    await bars('playing, frozen', 'press close', 'press pause');
    await bars('the scene alone', 'press stop', 'deselect');
    await bars('畫筆', 'press box');
    await bars('something to undo and a problem', 'press select', 'add_box 0 9 0 0.5 0.5 0.5 1', 'sheet_insert 0 event 0', 'sheet_insert 1 do remove @9999');
    for (const page of ['事件表', '對話', '節點圖', '資料表']) {
      await p.js(`game.pageLine('press more')`);
      await p.step(3);
      await p.tapAt(...await p.item(page) ?? [0, 0]);
      await bars(page);
      await bars(`${page}, playing`, 'press play');
      await bars(`${page}, stopped`, 'press stop');
    }
    await p.line('undo');
    await p.line('undo');
    await p.line('undo');
    await bars('back to the scene', 'press close');
    await p.fit(844, 390);
    await p.tapAt(...BODY); // 屬性 opens again, for the next size
    await p.step(3);
    check(`sizes: ${label}${w} x ${h}, the bars in ${count} states`, odd.length === 0, odd.slice(0, 6).join('; '));
    if (outDir) { await p.line('select 396'); await p.step(3); await p.shot(`${outDir}/panel_${label.replace(/\W+/g, '_')}${w}x${h}.png`); }
  });
}

async function hands() {
  const p = await open();
  const journal = async () => (await p.lines()).length;
  const mid = (r) => [(r[0] + r[2] / 2) / p.density, (r[1] + r[3] / 2) / p.density];
  const over = async () => { // 更多 open; a point of the menu on the panel, one of the panel beside it, and what is under each
    await p.tapAt(...mid((await p.state()).ui.rects.top[3]));
    const { ui } = await p.state(), px = 1 / p.density, m = ui.rects.popup.map((v) => v * px), r = ui.rects.panel.map((v) => v * px);
    const on = [(Math.max(m[0], r[0]) + Math.min(m[0] + m[2], r[0] + r[2])) / 2, m[1] + 30];
    return { open: ui.pop !== 0, m, r, on, under: await p.js(`!!document.elementFromPoint(${on}).closest('.menu')`), beside: await p.js(`document.elementFromPoint(${(m[0] + m[2] + r[0] + r[2]) / 2}, ${m[1] + 90}).tagName`), up: await p.js(`getComputedStyle(document.querySelector('.props')).display !== 'none'`) };
  };
  let o = await over();
  check('menu: 更多 reaches over the panel, which stays up around it', o.open && o.m[0] + o.m[2] > o.r[0] + 20 && o.up && o.under && o.beside === 'CANVAS', JSON.stringify(o));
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
  await p.line('deselect'); // the button goes away under the finger
  await p.step(3);
  const gone = await p.js(`!document.elementFromPoint(${plus})?.closest('button')`);
  n1 = await journal();
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: a button that goes away under one takes no tap', gone && (await journal()) === n1, `${(await journal()) - n1} new lines, gone ${gone}`);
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
  const ms = await cost(p, 'window.shell.panel.poll();', 0.5);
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

async function tools() { // fingers on the bars
  const p = await open(), scene = [300, 330]; // on the scene, on no body
  const at = (bar, name) => p.js(`(() => { const r = ${button(bar, name)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const now = async () => { const s = await p.state(); return { tool: s.ui.tool, tab: s.ui.tab, playing: s.playing, pop: s.ui.pop, cam: s.touch.cam.join(), all: JSON.stringify([s.ui.tool, s.playing, s.selection, s.journal.length, s.ui.clicks, s.touch.cam, s.ui.pop, s.refused]) }; };
  const slide = async (...points) => { // one finger along these points
    await p.touch('touchStart', [points[0]]);
    await p.step();
    for (let i = 1; i < points.length; i++) for (let k = 1; k <= 5; k++) { await p.touch('touchMove', [points[i].map((v, a) => points[i - 1][a] + (v - points[i - 1][a]) * k / 5)]); await p.step(); }
    await p.touch('touchEnd', []);
    await p.step(25);
  };
  const [select, brush, box, undo, redo, play] = await Promise.all(['選取', '畫筆', '框選', '復原', '重做', '試玩'].map((n) => at('tools', n)));
  const lit = (name) => p.js(`getComputedStyle(${button('tools', name)}).backgroundImage !== 'none'`);
  let was = await now();
  await slide(brush, [brush[0] + 150, brush[1] + 60]);
  let is = await now();
  check('fingers: one that slides off 畫筆 presses nothing and leaves the camera', is.all === was.all, `${was.all}, then ${is.all}`);
  await slide(play, scene, [scene[0] + 90, scene[1]]);
  is = await now();
  check('fingers: nor does one that goes on from 試玩 over the scene', is.all === was.all, is.all);
  await slide(brush, box);
  check('fingers: nor one that goes from 畫筆 to 框選', (await now()).all === was.all, (await now()).all);
  await slide(brush, scene, brush);
  is = await now();
  check('fingers: one that comes back to 畫筆 does', is.tool === 1 && is.cam === was.cam, `tool ${is.tool}`);
  await slide([brush[0] - 14, brush[1] - 10], [brush[0] + 14, brush[1] + 10]);
  await slide([box[0] - 14, box[1] - 10], [box[0] + 14, box[1] + 10]);
  is = await now();
  check('fingers: rolling 28 px on a button is a tap', is.tool === 2 && is.cam === was.cam, `tool ${is.tool}`);
  await p.tapAt(...select);
  was = await now();
  await slide(scene, [200, 300], brush);
  is = await now();
  check('fingers: one that comes from the scene onto 畫筆 turns the camera and presses nothing', is.cam !== was.cam && is.tool === 0, `tool ${is.tool}, camera ${was.cam} to ${is.cam}`);
  // two hands
  const list = await at('tabs', '物件');
  was = await now();
  await p.touch('touchStart', [[...scene, 1]]);
  for (let i = 1; i <= 5; i++) { await p.touch('touchMove', [[scene[0] - 8 * i, scene[1], 1]]); await p.step(); }
  const half = await now();
  await p.touch('touchStart', [[scene[0] - 40, scene[1], 1], [...list, 2]]);
  await p.step();
  await p.touch('touchEnd', [[...list, 2]]);
  await p.step(3);
  const both = await now();
  for (let i = 1; i <= 5; i++) { await p.touch('touchMove', [[scene[0] - 40 - 8 * i, scene[1], 1]]); await p.step(); }
  await p.touch('touchEnd', []);
  await p.step(25);
  is = await now();
  check('fingers: 物件 counts while another finger turns the camera, which goes on turning', was.cam !== half.cam && half.tab === 0 && both.tab === 1 && is.cam !== both.cam, `tabs ${[was, half, both, is].map((s) => s.tab)}, cameras ${[was, half, both, is].map((s) => s.cam)}`);
  await p.tapAt(...await at('tabs', '屬性'));
  await p.touch('touchStart', [[...select, 1]]);
  await p.touch('touchStart', [[...select, 1], [...brush, 2]]);
  const two = [await lit('選取'), await lit('畫筆')];
  await p.touch('touchEnd', [[...select, 1]]);
  await p.step(3);
  const first = (await now()).tool;
  await p.touch('touchEnd', []);
  await p.step(25);
  is = await now();
  check('fingers: two on two buttons press both, as each lifts', `${two}` === 'true,true' && first === 0 && is.tool === 1 && !(await lit('選取')) && !(await lit('畫筆')), `lit ${two}, tools ${first}, ${is.tool}`);
  await p.tapAt(...select);
  await p.touch('touchStart', [[box[0] - 10, box[1], 1], [box[0] + 10, box[1], 2]]);
  await p.step();
  await p.touch('touchEnd', [[box[0] - 10, box[1], 1]]);
  await p.step(3);
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: two on 框選 press it once', (await now()).tool === 2, `tool ${(await now()).tool}`);
  await p.tapAt(...select);
  // a button that has become another one when the finger on it lifts: 暫停 in the 事件表, where 事件 is once play has stopped
  await p.js(`game.pageLine('press more')`);
  await p.step(3);
  await p.tapAt(...await p.item('事件表'));
  await p.js(`game.pageLine('press play')`);
  await p.step(3);
  const [pause, stop] = [await at('tools', '暫停'), await at('tools', '停止')], lines = async () => (await p.lines()).length;
  await p.touch('touchStart', [[...pause, 1]]);
  await p.step();
  await p.touch('touchStart', [[...pause, 1], [...stop, 2]]);
  await p.step();
  await p.touch('touchEnd', [[...stop, 2]]);
  await p.step(3);
  const [there, since, still] = [await p.js(`document.elementFromPoint(${pause}).closest('button').textContent`), await lines(), (await now()).playing];
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: one still on 暫停 when play stops does not press 事件, which is there now', there === '事件' && !still && (await lines()) === since, `${there}, playing ${still}, ${(await lines()) - since} new lines: ${(await p.lines()).slice(since)}`);
  await p.line('select 396');
  for (const id of ['close', 'checks', 'checks']) { await p.js(`game.pageLine('press ${id}')`); await p.step(3); } // 問題 and back to the tabs
  // what lights up
  await p.touch('touchStart', [brush]);
  const light = [await lit('畫筆')];
  await p.touch('touchMove', [[brush[0] + 150, brush[1]]]);
  await p.sleep(50);
  light.push(await lit('畫筆'));
  await p.touch('touchEnd', []);
  await p.step(25);
  check('fingers: a button is lit while one is on it and not once it slid off', `${light}` === 'true,false', `${light}`);
  // what is off, and the bar between two buttons
  was = await now();
  const off = await p.js(`['復原', '重做'].map((n) => [...document.querySelectorAll('.tools button')].find((b) => b.textContent === n).disabled)`);
  for (const to of [undo, redo, [redo[0], (undo[1] + redo[1]) / 2], [select[0], (select[1] + brush[1]) / 2]]) await p.tapAt(...to);
  check('off: 復原 and 重做 with nothing to take back, and the bar between two buttons, do nothing', `${off}` === 'true,true' && (await now()).all === was.all, `${off}, ${(await now()).all}`);
  await p.touch('touchStart', [undo]);
  const dark = await lit('復原');
  await p.touch('touchEnd', []);
  await p.step(25);
  check('off: nor do they light up', !dark);
  // a thumb is wider than what is between two buttons: what lies under its middle gets it, also when that is the scene
  await p.js(`(() => {
    const canvas = document.querySelector('canvas'), name = (e) => e?.dataset.id ?? e?.getAttribute('aria-label') ?? (e?.textContent || e?.tagName);
    const judge = (e, got) => { // the scene, the button that is lit, or nothing
      const under = document.elementFromPoint(e.clientX, e.clientY), want = under === canvas ? canvas : under.closest('button');
      thumbs.all++;
      if (got !== want) thumbs.stray.push([Math.round(e.clientX), Math.round(e.clientY)] + ': ' + name(got) + ', not ' + name(want));
    };
    window.thumbs = { all: 0, stray: [] };
    window.sift = (e) => { // the page lights a button; nothing comes to a press, and the module hears nothing
      if (e.type === 'pointerdown' && e.target !== canvas) return;
      e.stopImmediatePropagation();
      if (e.type === 'pointerdown') judge(e, canvas);
    };
    window.sifted = (e) => judge(e, document.querySelector('.panel .held'));
    for (const type of ['pointerdown', 'pointermove', 'pointerup']) addEventListener(type, sift, true);
    addEventListener('pointerdown', sifted);
  })()`);
  for (let y = 3; y < 390; y += 9) {
    let last;
    for (let x = 3; x < 844; x += 9) { p.touch('touchStart', [[x, y, 1, 15]]); last = p.touch('touchEnd', []); }
    await last;
  }
  const thumbs = await p.js(`(() => { for (const type of ['pointerdown', 'pointermove', 'pointerup']) removeEventListener(type, sift, true); removeEventListener('pointerdown', sifted); return thumbs; })()`);
  check('fingers: a thumb presses what lies under its middle, in the whole window', thumbs.all === 43 * 94 && thumbs.stray.length === 0, `${thumbs.stray.length} of ${thumbs.all} went to another: ${thumbs.stray.slice(0, 3).join('; ')}`);
  // a text field is open: a tap on a button that is off ends the edit, as one beside it does
  const type = async (text) => { for (const c of text) for (const kind of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type: kind, key: c, code: `Key${c.toUpperCase()}`, windowsVirtualKeyCode: c.toUpperCase().charCodeAt(0), ...(kind === 'keyDown' ? { text: c } : {}) }); await p.step(); } };
  const wants = () => p.js(`document.activeElement.tagName === 'INPUT'`);
  await p.js(`game.pageLine('press more')`);
  await p.step(3);
  await p.tapAt(...await p.item('對話'));
  await p.tapAt(...await at('tools', '對話')); // a new section
  const field = await p.js(`(() => { const r = document.querySelector('.sheet .title input').getBoundingClientRect(); return [r.right - 20, r.y + r.height / 2]; })()`), edits = [];
  for (const text of ['kk', 'm']) {
    await p.tapAt(...field);
    edits.push(await wants());
    await type(text);
    await p.tapAt(...await at('tools', '重做'));
    edits.push(await wants(), (await p.lines()).at(-1));
  }
  check('off: with a text field open, a tap on 重做 ends the edit, and the field opens again', `${edits}` === 'true,false,dialogue_section_rename 0 s1kk,true,false,dialogue_section_rename 0 s1kkm', `${edits}`);
  await p.js(`while (game.state().can_undo) { game.console('undo'); game.step(1, false); }`);
  for (const id of ['close', 'checks', 'checks']) { await p.js(`game.pageLine('press ${id}')`); await p.step(3); }
  // beside an open menu
  await p.tapAt(...await at('top', '更多'));
  const menu = await now();
  await p.tapAt(...play);
  const shut = await now();
  await p.tapAt(...await at('top', '更多'));
  await p.tapAt(...await at('top', '更多'));
  is = await now();
  check('menu: a tap on 試玩 beside 更多 only closes it, and so does a second one on 更多', menu.pop !== 0 && shut.pop === 0 && !shut.playing && is.pop === 0, `${[menu, shut, is].map((s) => `${s.pop} ${s.playing}`)}`);
  // the keyboard stays the scene's
  await p.tapAt(...brush);
  const focus = await p.js(`document.activeElement === document.body || document.activeElement.tagName === 'CANVAS'`);
  await p.tapAt(...select);
  await p.line('add_box 0 9 0 0.5 0.5 0.5 1');
  was = await now();
  await p.tapAt(...await at('tabs', '物件'));
  await p.tapAt(...await at('tabs', '屬性'));
  for (const [type, key, code, vk, modifiers] of [['rawKeyDown', 'Control', 'ControlLeft', 17, 2], ['rawKeyDown', 'z', 'KeyZ', 90, 2], ['keyUp', 'z', 'KeyZ', 90, 2], ['keyUp', 'Control', 'ControlLeft', 17, 0]]) {
    await p.send('Input.dispatchKeyEvent', { type, key, code, windowsVirtualKeyCode: vk, modifiers });
    await p.step(2);
  }
  check('keys: a tapped button takes no keys, Ctrl+Z is still the undo', focus && (await p.lines()).at(-1) === 'undo', `${focus}, ${(await p.lines()).at(-1)}`);
  // what a screen reader is told
  const told = async () => p.js(`[...document.querySelectorAll('.buttons')].filter((e) => e.getClientRects().length).map((e) => e.getAttribute('role') + ' ' + e.getAttribute('aria-label') + ': ' + [...e.querySelectorAll('button')].filter((b) => b.getClientRects().length)
    .map((b) => (b.getAttribute('role') === 'tab' ? 'tab ' : '') + (b.getAttribute('aria-label') ?? b.textContent) + ['aria-pressed', 'aria-selected', 'aria-expanded'].map((n) => (b.hasAttribute(n) ? ' ' + n.slice(5) + ' ' + b.getAttribute(n) : '')).join('') + (b.disabled ? ' off' : '')).join(', '))`);
  const says = await told();
  await p.line('play');
  await p.step(3);
  await p.tapAt(...await at('top', '暫停'));
  const plays = (await told())[0].replace(/[\d.]+ ms/, 'N ms');
  await p.line('stop');
  await p.step(3);
  const want = ['toolbar 編輯器: 顯示與鎖定 expanded false, 更多 expanded false, 未儲存 expanded false',
    'toolbar 工具: 選取 pressed true, 畫筆 pressed false, 框選 pressed false, 復原 off, 重做, 試玩',
    'tablist 分頁: tab 屬性 selected true, tab 物件 selected false, tab 素材 selected false', 'group 面板: 關閉'];
  const wantPlays = 'toolbar 編輯器: 顯示與鎖定 expanded false, 更多 expanded false, 效能 暫停 N ms expanded false, 繼續';
  check('told: the bars, their buttons, which is chosen, open or off', `${says}` === `${want}` && plays === wantPlays, [...says, plays].join(' | '));
  // turned upright there is one page that asks to turn it back
  await p.fit(390, 844);
  const upright = await p.js(`document.querySelector('.panel').hidden`);
  await p.fit(844, 390);
  check('upright: no bar and no panel, and they come back', upright && !(await p.js(`document.querySelector('.panel').hidden`)));
  await p.touch('touchStart', [play]);
  await p.fit(390, 844);
  await p.fit(844, 390);
  const turned = await lit('試玩');
  await p.touch('touchEnd', []);
  await p.step(25);
  check('upright: a finger on 試玩 while the phone turns there and back starts nothing', !turned && !(await now()).playing, `lit ${turned}, playing ${(await now()).playing}`);
  // ms per frame while playing: the time in the status changes with every frame
  await p.line('play');
  await p.step(3);
  await p.js(`(() => {
    const real = game.pagePanel;
    window.label = [...document.querySelectorAll('.chip span')].find((e) => e.getClientRects().length);
    window.runs = window.changed = 0;
    game.pagePanel = () => real().replace(/"[\\d.]+ ms"/, '"' + (10 + runs % 100 / 10).toFixed(1) + ' ms"');
  })()`);
  const ms = await cost(p, 'const was = label.textContent; runs++; window.shell.panel.poll(); label.getBoundingClientRect(); if (label.textContent !== was) changed++;', 0.5);
  const [runs, changed] = await p.js('[runs, changed]');
  check('cost: the bars take at most 0.5 ms per frame while playing', changed === runs && ms > 0 && ms <= 0.5, `${ms.toFixed(3)} ms, ${changed} of ${runs} frames changed the status`);
  done('tools', p);
}

async function frames() { // the page shows the bars of the frame that the module has drawn, so both must be of one moment
  const p = await open(), boxes = () => p.js(`[...document.querySelectorAll('.panel .ground, .panel button, .props')].filter((e) => e.getClientRects().length)
    .map((e) => { const r = e.getBoundingClientRect(); return [e.dataset.id ?? e.className, ...[r.x, r.y, r.width, r.height].map(Math.round)].join(' '); }).join(', ')`);
  const press = (id) => () => p.js(`game.pageLine('press ${id}')`);
  const row = (name) => async () => { // of the menu 更多, which this opens
    await press('more')();
    await p.step(3);
    await p.touch('touchStart', [await p.item(name)]);
    await p.step();
    await p.touch('touchEnd', []);
  };
  const wrong = [];
  let steps = 0;
  for (const [w, h] of [[844, 390], [800, 280]]) { // in the second 試玩 is in the top row
    await p.fit(w, h);
    await p.line('deselect');
    await p.step(3);
    for (const [what, act] of [['試玩', press('play')], ['停止', press('stop')], ['顯示與鎖定', press('filter')], ['closed again', press('filter')],
      ['a tap on a body', async () => { await p.touch('touchStart', [[w / 2 + (BODY[0] - 422) * h / 390, h / 2 + (BODY[1] - 195) * h / 390]]); await p.step(); await p.touch('touchEnd', []); }],
      ['問題', press('checks')], ['關閉', press('close')], ['工具列放右邊', row('工具列放右邊')], ['工具列放左邊', row('工具列放左邊')], ['隱藏形狀列', row('隱藏形狀列')], ['顯示形狀列', row('顯示形狀列')],
      ['事件表', row('事件表')], ['試玩 in it', press('play')], ['停止 in it', press('stop')], ['back to the scene', press('to_scene')], ['資料表', row('資料表')], ['back from it', press('to_scene')]]) {
      await act();
      const seen = [await boxes()];
      for (let i = 0; i < 6; i++) { await p.step(); seen.push(await boxes()); }
      const turns = seen.filter((b, i) => i && b !== seen[i - 1]).length;
      steps++;
      if (turns !== 1) wrong.push(`${w} x ${h}, ${what}: ${turns}`);
    }
  }
  check(`frames: ${steps} presses, each moves the bars and the panel once`, wrong.length === 0, wrong.join('; '));
  done('frames', p);
}

async function glide() { // the list as a phone's browser scrolls it
  const p = await open({ phone: true });
  const journal = async () => (await p.lines()).length, chosen = () => p.js(`document.querySelector('.props .cell.on small').textContent`);
  const list = `document.querySelector('.props .list')`, top = () => p.js(`${list}.scrollTop`), rewind = async () => { await p.js(`${list}.scrollTop = 0`); await p.sleep(150); };
  const box = await p.js(`(() => { const r = ${list}.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; })()`), x = box[0] + box[2] / 2;
  await p.js(TOUCHED(list));
  await p.js(`(() => {
    addEventListener('pointerdown', (e) => { window.under = e.target.closest('.list button')?.innerText.replace(/\\s+/g, ' ') ?? ''; }, true);
    window.stall = (after, ms) => { setTimeout(() => { const t = performance.now(); while (performance.now() - t < ms); }, after); }; })()`);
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
  let stops = 0, late = 0;
  for (let i = 0; i < 90 && stops < 6; i++) { // on a slow machine many fingers come too late or land beside a button
    const wait = late > 2 ? 0 : 60 + 30 * (i % 8); // too late three times in a row: no longer wait on purpose
    await rewind();
    const [n, c] = [await journal(), await chosen()];
    await flick();
    await p.sleep(wait);
    await press([box[0] + box[2] * [0.17, 0.5, 0.83][i % 3], box[1] + box[3] * [0.3, 0.6][i % 2]]);
    const under = await p.js('window.under');
    const over = (await top()) > free - 20 || (await p.js('window.still')); // the list had stopped by itself
    late = over ? late + 1 : 0;
    if (!under || over) continue;
    stops++;
    const got = (await p.lines()).slice(n);
    if (got.length || (await chosen()) !== c) hit.push(`${under}: ${got.join(', ') || 'chosen'}`);
    for (let k = 0; k < got.length; k++) await p.line('undo');
    await p.step(3);
  }
  check('glide: a finger that stops the moving list presses nothing', stops >= 3 && hit.length === 0, `the list goes ${Math.round(free)} px by itself, ${stops} stops on a button, pressed ${JSON.stringify(hit)}`);
  const slow = [];
  for (const [after, ms, wait] of [[330, 300, 250], [330, 700, 300], [300, 900, 700], [200, 1200, 600]]) { // the page is busy while the finger comes: it hears first that the list stopped, then of the finger
    await rewind();
    await p.tap('x');
    const [n, c] = [await journal(), await chosen()];
    await p.js(`stall(${after}, ${ms})`);
    await flick();
    await p.sleep(wait);
    await press([box[0] + box[2] / 2, box[1] + box[3] * 0.6]);
    if (await p.js('window.under && !window.still')) slow.push((await journal()) === n && (await chosen()) === c);
  }
  check('glide: nor on a page that was busy meanwhile', slow.length > 0 && slow.every(Boolean), slow.join());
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

async function mouse_scene() { // the mouse on the scene, and the keys that go through the page
  const p = await open({ mouse: true, density: 1 });
  await p.fit(1280, 720);
  await p.sleep(400);
  const cam = async () => (await p.state()).touch.cam.join();
  await p.line('deselect');
  await p.js(`game.pageLine('press close')`);
  await p.step(3);
  const press = async (type, x, y, more) => { await p.point(type, x, y, more); await p.step(2); };
  const click = async (x, y) => { await press('mouseMoved', x, y, { button: 'none', buttons: 0 }); await press('mousePressed', x, y); await press('mouseReleased', x, y); await p.step(25); };
  const n0 = (await p.lines()).length;
  await click(640, 400);
  const lines = (await p.lines()).slice(n0);
  check('mouse on the scene: a click selects what is under it', lines.some((l) => /select \d+/.test(l)), lines.join('; ') || 'no line');
  const drag = async (x0, y0, x1, y1) => {
    await press('mouseMoved', x0, y0, { button: 'none', buttons: 0 });
    await press('mousePressed', x0, y0);
    for (let i = 1; i <= 8; i++) await press('mouseMoved', x0 + ((x1 - x0) * i) / 8, y0 + ((y1 - y0) * i) / 8);
    await press('mouseReleased', x1, y1);
    await p.step(25);
  };
  await p.js(`game.pageLine('press close')`);
  await p.step(3);
  const was = await cam(), chosen = (await p.lines()).length;
  await drag(500, 500, 700, 420);
  check('mouse on the scene: a drag turns the camera and selects nothing', was !== await cam() && (await p.lines()).length === chosen, await cam());
  // beside an open menu a click only closes it
  await p.js(`game.pageLine('press more')`);
  await p.step(3);
  const n1 = (await p.lines()).length, open1 = await p.js(`!!document.querySelector('.panel .menu')`);
  await click(1000, 600);
  check('mouse on the scene: a click beside 更多 closes it and selects nothing', open1 && (await p.lines()).length === n1 && await p.js(`JSON.parse(game.pagePanel()).panel.menu === null`), (await p.lines()).slice(n1).join('; '));
  // Tab goes through the buttons, which show it; Space and Enter press one
  const key = async (name, code, vk, text) => { for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, key: name, code, windowsVirtualKeyCode: vk, ...(type === 'keyDown' && text ? { text } : {}) }); await p.step(3); } };
  const names = [], rings = [];
  for (let i = 0; i < 6; i++) {
    await key('Tab', 'Tab', 9);
    names.push(await p.js(`(() => { const e = document.activeElement; return e.closest?.('.panel') ? (e.getAttribute('aria-label') || e.textContent) : ''; })()`));
    rings.push(await p.js(`getComputedStyle(document.activeElement).outlineStyle`));
  }
  check('keys: Tab goes from button to button, each with a ring', names.every(Boolean) && new Set(names).size === 6 && rings.every((r) => r === 'solid'), `${names.join('、')} / ${rings}`);
  const tool = async () => p.js(`${button('tools', '畫筆')}.classList.contains('on')`);
  await p.js(`${button('tools', '畫筆')}.focus()`);
  const off = !await tool();
  await key(' ', 'Space', 32, ' ');
  check('keys: Space presses the button that has it', off && await tool());
  await p.js(`${button('tools', '框選')}.focus()`);
  await key('Enter', 'Enter', 13, '\r');
  check('keys: Enter too', await p.js(`${button('tools', '框選')}.classList.contains('on')`));
  if (outDir) await p.shot(`${outDir}/panel_focus.png`);
  done('mouse_scene', p);
}

async function mouse() { // a computer's browser: a mouse, no touch screen
  const p = await open({ mouse: true, density: 1 });
  await p.fit(1280, 720);
  await p.sleep(400); // the browser is done with a tap (the one that opened the panel) only a moment later; what the mouse is on is forgotten then
  const journal = async () => (await p.lines()).length, move = async (x, y) => { await p.point('mouseMoved', x, y); await p.step(2); };
  const at = (name) => p.js(`(() => { const r = ${find(name)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const plus = await at('增加'), wrong = [...await p.js(LAYOUT.replace('CUT_OK', '"none-of-them"')), ...await p.js(SHAPE), ...await p.js(BARS_LAYOUT.replace('SAFE', '[0, 0, 0, 0]'))];
  check('mouse: 1280 x 720', wrong.length === 0, wrong.slice(0, 6).join('; '));
  // what counts as a click, on the panel and on a bar; `count` goes up with each
  const click = async (name, e, count) => {
    const to = await p.js(`(() => { const r = ${e}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`), back = () => p.js(`getComputedStyle(${e}).backgroundImage`);
    await move(300, 200);
    const looks = [await back()], n = await count(), clicks = [];
    await move(...to);
    looks.push(await back());
    for (const [up, more] of [[to], [[to[0] < 640 ? to[0] + 200 : to[0] - 200, to[1]]], [to, { button: 'right' }]]) { // lifted on it, beside it, the other button
      await p.point('mousePressed', ...to, more);
      await p.step(2);
      looks.push(await back());
      await p.point('mouseMoved', ...up, more);
      await p.point('mouseReleased', ...up, more);
      await p.step(25);
      clicks.push((await count()) - n);
    }
    check(`mouse: ${name} is lit under it and lighter while pressed`, looks[0] === 'none' && new Set(looks.slice(0, 3)).size === 3, looks.slice(0, 3).join(', '));
    check(`mouse: a click on ${name} counts, one that ends beside it or with the other button does not`, `${clicks}` === '1,1,1', `counted after each: ${clicks}`);
  };
  await click('+', find('增加'), journal);
  await click('畫筆', button('tools', '畫筆'), async () => (await p.state()).ui.clicks.length);
  await click('物件', button('tabs', '物件'), async () => (await p.state()).ui.clicks.length);
  { // the page never saw how a press ended: what follows does not finish it
    const to = await p.js(`(() => { const r = ${button('tools', '框選')}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`), n = (await p.state()).ui.clicks.length;
    await p.point('mousePressed', ...to);
    await p.point('mouseMoved', 300, 300, { button: 'none', buttons: 0 });
    await p.point('mouseReleased', 300, 300);
    for (const type of ['mousePressed', 'mouseReleased']) await p.point(type, ...to, { button: 'right' });
    await p.step(3);
    check('mouse: a press whose end the page never saw is over with the next one', (await p.state()).ui.clicks.length === n, JSON.stringify((await p.state()).ui.clicks.slice(n)));
  }
  await p.line('select 396');
  for (const id of ['select', 'props']) { await p.js(`game.pageLine('press ${id}')`); await p.step(3); }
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
  const status = await p.js(`(() => { const r = ${button('top', 'status')}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const over = (px, py) => p.js(`(() => { const e = document.elementFromPoint(${px}, ${py}); return (e.closest('button') ?? e).tagName; })()`), title = await p.js(`(() => { const r = document.querySelector('.props .names').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const seen = [await over(...title)], bar = [await over(...status)];
  await key('`', 'Backquote', 192);
  for (let i = 0; i < 4; i++) { for (const c of 'tick') await key(c, `Key${c.toUpperCase()}`, c.toUpperCase().charCodeAt(0)); await key('Enter', 'Enter', 13); } // each leaves lines in it
  seen.push(await over(...title), await over(...plus));
  bar.push(await over(...status));
  await key('`', 'Backquote', 192);
  seen.push(await over(...title));
  bar.push(await over(...status));
  check('screens: the console shows over the panel and the bars, the rest of the panel stays', seen[0] !== 'CANVAS' && seen[1] === 'CANVAS' && seen[2] === 'BUTTON' && seen[3] === seen[0] && `${bar}` === 'BUTTON,CANVAS,BUTTON', `at the title, with the console open, at +, closed again: ${seen}; at the status: ${bar}`);
  const hidden = () => p.js(`document.querySelector('.panel').hidden`), photo = [await hidden()];
  await key('F9', 'F9', 120);
  photo.push(await hidden());
  await key('F9', 'F9', 120);
  photo.push(await hidden());
  check('screens: photo mode hides the panel and the bars', `${photo}` === 'false,true,false', `${photo}`);
  // the frame times (F3): over the bars, which show through and still work
  const under = await p.js(`(() => { const r = ${button('tools', '選取')}.getBoundingClientRect(); return [r.x + 12, r.y + 12]; })()`), brush = await p.js(`(() => { const r = ${button('tools', '畫筆')}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  await move(300, 400);
  const plain = await p.seen(...under);
  const times = async () => { for (const how of ['hold', 'release']) { await p.js(`game.${how}('F3')`); await p.pixel(...under); } }; // only a frame that is drawn takes the key
  await times();
  const [both, below] = [await p.seen(...under), await p.pixel(...under)];
  for (const type of ['mousePressed', 'mouseReleased']) await p.point(type, ...brush);
  await p.step(3);
  const chosen = (await p.state()).ui.tool;
  await times();
  await p.js(`game.pageLine('press select')`);
  await move(300, 400);
  const after = await p.seen(...under), mixed = below.map((v, i) => 0.82 * v + 0.18 * plain[i]); // its ground lets that much through
  check('screens: the frame times (F3) show over the bars, which shine through and still work', both.every((v, i) => Math.abs(v - mixed[i]) <= 2) && chosen === 1 && `${after}` === `${plain}`, `the bar ${plain}, with the times ${both}, the times alone ${below}, tool ${chosen}, closed again ${after}`);
  const own = [];
  for (const [open, close] of [['app_licenses', [1, 0]], ['app_telemetry', [2, 0]]].map(([f, ops]) => ops.map((op) => `window.shell.x.${f}(window.shell.app, ${op}); 1`))) {
    for (const call of [open, close]) { await p.js(call); await p.step(2); own.push(await hidden()); }
  }
  check('screens: so do the licences and the question about telemetry', `${own}` === 'true,false,true,false', `${own}`);
  // what a screen reader is told, and a high-contrast theme
  const told = await p.js(`(() => { const on = (e) => e.getAttribute('aria-pressed'), cells = [...document.querySelectorAll('.props .list button.cell')];
    return { chosen: cells.filter((e) => on(e) === 'true').map((e) => e.innerText.replace(/\\s+/g, ' ')), not: cells.filter((e) => on(e) === 'false').length, kind: [...document.querySelectorAll('.props .kind button')].map(on), material: ${find('材質種類')}.ariaLabel }; })()`);
  check('told: which value is chosen, 靜態 or 動態, what the kind button is for', told.chosen.length === 1 && told.not === CELLS.length - 1 && `${told.kind}` === 'false,true' && /^材質種類 /.test(told.material), JSON.stringify(told));
  await p.send('Emulation.setEmulatedMedia', { features: [{ name: 'forced-colors', value: 'active' }] });
  const [on, off] = await p.js(`['x', 'y'].map((n, i) => getComputedStyle(document.querySelectorAll('.props .list button.cell')[i]).borderColor)`);
  const [tool, other] = await p.js(`[${button('tools', '選取')}, ${button('tools', '框選')}].map((e) => getComputedStyle(e).backgroundColor)`);
  check('forced colours: the chosen value and the chosen tool still look different', on !== off && tool !== other, `${on}, ${off}; ${tool}, ${other}`);
  done('mouse', p);
}

async function broken() {
  for (const file of readdirSync(new URL('editor/web/', root))) { // without one of the others panel.mjs, which needs them all, does not start
    const p = await openPage({ chrome, url: `${base}/index.html?offscreen&nomusic`, block: [`*/${file}`] });
    const text = await p.js(`(() => { const s = document.getElementById('splash'); return s && !s.classList.contains('gone') ? s.innerText : ''; })()`);
    check(`broken: without ${file} the page says so`, text.includes(file === 'panel.css' ? file : 'panel.mjs'), text.slice(0, 120));
    p.close();
  }
}

// The colour picker of a material: fingers on the square and the strip, a typed number, the keys, what else happens meanwhile.
async function colour() {
  const p = await open(), wrong = [], same = (what, got, want) => { if (JSON.stringify(got) !== JSON.stringify(want)) wrong.push(`${what}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`); };
  const box = (e) => p.js(`(() => { const e = ${e}; if (!e?.getClientRects().length) return null; const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()`);
  const at = async (sel, x = 0.5, y = 0.5) => { const r = await box(`document.querySelector('${sel}')`); return [r[0] + r[2] * x, r[1] + r[3] * y]; };
  const row = '.props .cell.wide', square = '.colour .square', hue = '.colour .hue', done_ = '.props .bar .main', field = '.props .bar:has(.main) input';
  const key = async (name, type = 'both', modifiers = 0) => { for (const t of type === 'both' ? ['rawKeyDown', 'keyUp'] : [type]) await p.send('Input.dispatchKeyEvent', { type: t, key: name, code: name, modifiers, windowsVirtualKeyCode: { Enter: 13, Escape: 27, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40 }[name] }); await p.step(2); };
  const value = () => p.js(`document.querySelector('${field}').value`), since = async (n) => (await p.lines()).slice(n), count = async () => (await p.lines()).length;
  const drag = async (from, to, end = 'touchEnd') => { await p.touch('touchStart', [from]); for (let i = 1; i <= 6; i++) { await p.touch('touchMove', [[from[0] + (to[0] - from[0]) * i / 6, from[1] + (to[1] - from[1]) * i / 6]]); await p.sleep(20); await p.step(); } if (end) await p.touch(end, []); await p.step(3); };
  const reveal = async () => { await p.js(`document.querySelector('${row}').scrollIntoView({ block: 'center' })`); await p.sleep(100); await p.step(3); };
  await p.line('material_new zz pbr selection'); await p.line('material_set zz color 0.5 0.1 0.1'); await p.step(3);
  await reveal();
  same('the row', await p.js(`document.querySelector('${row}').innerText.replace(/\\s+/g, ' ').trim()`), '顏色 #BC5959');
  const h0 = await p.js(`document.querySelector('.props .list').getClientRects().length`);
  await p.tapAt(...await at(row)); await p.step(3);
  same('open: in the list\'s place', [h0, await p.js(`document.querySelector('.props .list').getClientRects().length`), await value()], [1, 0, '#BC5959']);
  let n = await count();
  await p.tapAt(...await at(done_)); await p.step(3);
  same('opened and closed: nothing is set', [await since(n), await box(`document.querySelector('${square}')`)], [[], null]);
  await reveal(); await p.tapAt(...await at(row)); await p.step(3);
  // a drag: the scene has the colour while the finger is down, the material only when it lifts
  await drag(await at(square, 0.5, 0.5), await at(square, 1, 0.01), null);
  same('while it is dragged', [await since(n), await value()], [[], await value()]);
  await p.touch('touchEnd', []); await p.step(3);
  let lines = await since(n);
  same('lifted: one line', [lines.length, /^material_set zz color 0?\.?\d/.test(lines[0] ?? ''), (await value()).slice(3)], [1, true, '0000']);
  await drag(await at(square, 0.5, 0.5), await at(square, 1.4, -0.4)); // beyond its corner
  same('beyond the corner: the pure hue', [await value(), (await since(n)).at(-1)], ['#FF0000', 'material_set zz color 1 0 0']);
  await drag(await at(hue, 0.1), await at(hue, 1 / 3));
  const green = await value(), [r, g, b] = [1, 3, 5].map((i) => parseInt(green.slice(i, i + 2), 16));
  same('a third of the hues: green', [r < 8, g, b < 8], [true, 255, true]);
  // grey and black keep the hue
  await drag(await at(square, 0.5, 0.5), await at(square, -0.2, 0.5)); const knob = () => p.js(`document.querySelector('${hue} i').style.left`), left = await knob();
  same('grey keeps the hue', Math.abs(parseFloat(left) - 100 / 3) < 1, true);
  await drag(await at(square, 0.5, 0.5), await at(square, 0.5, 1.3));
  same('black keeps it', [await value(), await knob()], ['#000000', left]);
  await drag(await at(square, 0.5, 0.5), await at(square, 1, -0.3));
  same('and it comes back', await value(), green);
  n = await count();
  await p.touch('touchStart', [await at(square, 0.2, 0.8)]); await p.step(); await p.touch('touchCancel', []); await p.step(3);
  same('cancelled: as before', [await since(n), await value()], [[], green]);
  await p.touch('touchStart', [await at(square, 0.2, 0.8)]); await p.step(2);
  await p.line('undo'); await p.step(3); const undone = await value(); await p.touch('touchEnd', []); await p.step(3);
  same('undone under the finger: it sets nothing', [await since(n), await value()], [['undo'], undone]);
  same('the undo is one drag', undone, '#000000');
  // the number
  const type = async (text, end = 'Enter') => { const n = await count(); await p.tapAt(...await at(field)); await p.send('Input.insertText', { text }); await key(end); return (await since(n)).join(' | '); };
  same('#fc0', [await type('#fc0'), await value()], ['material_set zz color 1 0.603827 0', '#FFCC00']);
  same('full width', [await type('＃１２３４５６'), await value()], ['material_set zz color 0.006049 0.034340 0.093059'.replace('0.034340', '0.03434'), '#123456']);
  same('the same again', await type('123456'), '');
  same('no colour', [await type('#12345'), await p.js(`document.querySelector('${field}').hasAttribute('aria-invalid')`)], ['', true]);
  await p.tapAt(...await at(field)); await key('Escape');
  same('Escape', await value(), '#123456');
  // the keys: one hold is one line
  await p.js(`document.querySelector('${square}').focus()`); n = await count();
  for (let i = 0; i < 5; i++) await key('ArrowLeft', 'rawKeyDown');
  same('held: nothing yet', await since(n), []);
  await key('ArrowLeft', 'keyUp');
  same('let go: one line', (await since(n)).length, 1);
  same('it says what it is', await p.js(`document.querySelector('${square}').getAttribute('aria-valuetext')`), '飽和度 74、明度 34');
  await p.js(`document.querySelector('${square}').blur()`);
  await key('Home'); await p.js(`document.querySelector('${square}').focus()`); await key('Home');
  same('Home', (await value()).match(/^#(..)\1\1$/) !== null, true);
  await key('End'); same('End', (await value()).slice(1, 3), '00');
  await p.js(`document.querySelector('${square}').blur()`);
  // what comes between
  const tab = (name) => p.js(`(() => { const b = [...document.querySelectorAll('.panel button')].find((b) => b.getClientRects().length && (b.textContent === '${name}' || b.getAttribute('aria-label') === '${name}')).getBoundingClientRect(); return [b.x + b.width / 2, b.y + b.height / 2]; })()`);
  const again = async () => { await reveal(); await p.tapAt(...await at(row)); await p.step(3); };
  for (const name of ['物件', '關閉']) {
    n = await count();
    const from = await at(square, 0.3, 0.3), other = await tab(name);
    await p.touch('touchStart', [[...from, 1]]); await p.step(2);
    await p.touch('touchStart', [[...from, 1], [...other, 2]]); await p.step(); await p.touch('touchEnd', [[...other, 2]]); await p.step(3);
    await p.touch('touchMove', [[from[0] + 9, from[1], 1]]); await p.sleep(40); await p.step(2); await p.touch('touchEnd', []); await p.step(3);
    same(`${name} under a held finger: it sets nothing`, (await since(n)).filter((l) => /^material/.test(l)), []);
    if (name === '關閉') { await p.line('deselect'); await p.step(2); await p.tapAt(...BODY); await p.step(3); } else { await p.tapAt(...await tab('屬性')); await p.step(3); }
    await again();
  }
  await p.line('nudge_body x 0.5'); await p.step(3);
  if (!await box(`document.querySelector('${square}')`)) wrong.push('closed by a move of the body');
  n = await count(); const before = await value();
  await p.touch('touchStart', [await at(square, 0.2, 0.8)]); await p.step(2); await p.line('undo'); await p.step(3); await p.touch('touchEnd', []); await p.step(3);
  same('another undo under the finger', [await since(n), await value()], [['undo'], before]);
  await p.tapAt(...await at(field)); await p.send('Input.insertText', { text: '#00FF00' }); n = await count();
  await drag(await at(square, 0.5, 0.5), await at(square, 1.2, 0.5));
  same('typed, then dragged: both', [(await since(n)).length, (await value()).slice(1, 3), (await value()).slice(5)], [2, '00', '00']);
  await type('#808080'); const h1 = await knob();
  await p.touch('touchStart', [await at(hue, 0.9)]); await p.step(2); await p.touch('touchCancel', []); await p.step(3);
  same('a cancelled hue on grey', await knob(), h1);
  await p.js(`document.querySelector('${square}').focus()`); await key('Escape'); await p.step(3);
  same('Escape: back', await box(`document.querySelector('${square}')`), null);
  await again();
  check('colour: fingers, a number and keys, one undo step each', wrong.length === 0, wrong.splice(0).slice(0, 6).join('; '));
  // where it lies: every window, large text
  const windows = async (q, t, sizes) => {
    for (const [w, h] of sizes) {
      await q.fit(w, h);
      const r = await q.js(`['${square}', '${hue}', '${field}', '${done_}'].map((q) => { const e = document.querySelector(q)?.getBoundingClientRect(); return e ? [e.top, e.bottom, e.left, e.right].map(Math.round) : null; })`), cut = await q.js(`(() => { const e = document.querySelector('${field}'); return e.scrollWidth > e.clientWidth; })()`);
      if (cut || !(r.every(Boolean) && r[0][1] <= r[1][0] + 1 && r[1][1] <= r[2][0] + 1 && r[2][3] <= r[3][2] + 1 && r[3][1] <= h && r[0][1] - r[0][0] >= 48 && r[1][1] - r[1][0] >= 44)) wrong.push(`${w}x${h} text ${t}: ${JSON.stringify(r)}`);
    }
  };
  same('whose colour', await p.js(`document.querySelector('.props .bar:has(.main) small').textContent`), 'zz');
  await windows(p, 1, [[844, 390], [800, 280], [568, 320]]); await p.fit(844, 390);
  const q = await open({ query: '&textscale=2' });
  await q.line('material_new zz pbr selection'); await q.step(3); await q.js(`document.querySelector('${row}').scrollIntoView({ block: 'center' })`); await q.sleep(100); await q.step(3);
  await q.tapAt(...await q.js(`(() => { const r = document.querySelector('${row}').getBoundingClientRect(); return [r.x + 40, r.y + r.height / 2]; })()`)); await q.step(3);
  await windows(q, 2, [[844, 390], [800, 280], [915, 412]]);
  if (outDir) await q.shot(`${outDir}/colour_big.png`);
  done('colour, large text', q);
  if (outDir) await p.shot(`${outDir}/colour.png`);
  check('colour: all of it on screen, nothing over another', wrong.length === 0, wrong.splice(0).join('; '));
  // it closes when there is nothing to pick for
  await p.line('play'); await p.step(4); same('played', await box(`document.querySelector('${square}')`), null);
  await p.line('stop'); await p.step(4); same('stopped: the list', await box(`document.querySelector('${square}')`), null);
  same('refused by the module', (await p.state()).refused, 0);
  check('colour: closed by play', wrong.length === 0, wrong.splice(0).join('; '));
  done('colour', p);
}
async function names() {
  const p = await open(), field = (i) => `document.querySelectorAll('.props .names input')[${i}]`;
  const middle = (e) => p.js(`(() => { const r = ${e}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const key = async (name) => { for (const type of ['rawKeyDown', 'keyUp']) await p.send('Input.dispatchKeyEvent', { type, key: name, code: name, windowsVirtualKeyCode: { Enter: 13, Escape: 27 }[name] }); await p.step(3); };
  const words = (text) => p.send('Input.insertText', { text });
  const is = (i) => p.js(`(() => { const e = ${field(i)}; return [e.value, e.placeholder, e.hasAttribute('aria-invalid')]; })()`);
  const type = async (i, text, end = 'Enter') => { const n = (await p.lines()).length; await p.tapAt(...await middle(field(i))); await words(text); await key(end); return (await p.lines()).slice(n).join(' | '); };
  const wrong = [], same = (what, got, want) => { if (JSON.stringify(got) !== JSON.stringify(want)) wrong.push(`${what}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`); };
  same('at first', [await is(0), await is(1)], [['', '膠囊 396', false], ['', '無', false]]);
  same('a name', [await type(0, ' 英雄  一 '), await is(0)], ['name_selection 英雄  一', ['英雄  一', '', false]]);
  same('the same again', await type(0, '英雄  一'), '');
  same('too long', [await type(0, '長'.repeat(65)), await is(0)], ['', ['長'.repeat(65), '', true]]);
  await p.tapAt(...await middle(field(0))); await key('Escape');
  same('Escape', await is(0), ['英雄  一', '', false]);
  same('64 characters outside the first plane', [await type(0, '\u{1f525}'.repeat(64)), await is(0)], [`name_selection ${'\u{1f525}'.repeat(64)}`, ['\u{1f525}'.repeat(64), '', false]]);
  await p.tapAt(...await middle(field(0))); await p.js(`${field(0)}.value = ''; 1`); await key('Enter');
  same('no name', [(await p.lines()).at(-1), await is(0)], ['name_selection', ['', '膠囊 396', false]]);
  same('a group', [await type(1, '主角'), await is(1)], ['group_selection 主角', ['主角', '', false]]);
  await p.line('select 397 add'); await p.step(3);
  same('two that differ', [await is(0), await is(1)], [['', '已選 2 個', false], ['', '—', false]]);
  same('too long with a number', [await type(0, '長'.repeat(63)), await is(0)], ['', ['長'.repeat(63), '已選 2 個', true]]);
  same('names for both', await type(0, '隊友'), 'name_selection 隊友');
  same('one group', [await type(1, '主角'), await is(1)], ['group_selection 主角', ['主角', '', false]]);
  await p.tapAt(...await middle(field(1))); await words('別組'); let n = (await p.lines()).length;
  await p.line('select 398'); await p.step(3); await key('Enter');
  same('another body meanwhile', (await p.lines()).slice(n), ['select 398']);
  check('names: typed in 屬性, one line each, refused, emptied, for several', wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));

  // the group's row: its triangle folds it, its name selects it; both are taps on the page
  await p.js(`game.pageLine('press entities')`); await p.step(3);
  await p.js(`document.querySelector('.entities .rows').scrollTop = 0`); await p.sleep(100); await p.step(3); // the scroll event comes with the browser's next frame
  const row = `document.querySelector('.entities .group')`, count = () => p.js(`document.querySelectorAll('.entities .member').length`), sel = async () => (await p.state()).selection.join(' ');
  same('the group is first', await p.js(`[...document.querySelectorAll('.entities .row')].slice(0, 4).map((e) => e.innerText.replaceAll('\\n', ' ').trim().slice(0, 4)).join()`), '主角 2,隊友 1,隊友 2,方塊 0');
  n = (await p.lines()).length;
  await p.tapAt(...await middle(`${row}.firstChild`)); await p.step(3);
  same('folded', [await count(), await sel(), (await p.lines()).length - n], [0, '398', 0]);
  await p.tapAt(...await middle(`${row}.lastChild`)); await p.step(3);
  same('selected', [await count(), await sel()], [0, '396 397']);
  await p.tapAt(...await middle(`${row}.firstChild`)); await p.step(3);
  same('open again, all lit', [await count(), await p.js(`document.querySelectorAll('.entities .on').length`)], [2, 4]);
  await p.js(`game.pageLine('search 隊友 2')`); await p.step(3);
  n = (await p.lines()).length;
  await p.tapAt(...await middle(`${row}.lastChild`)); await p.step(3);
  same('a tap on it in a search', [await sel(), (await p.lines()).slice(n)], ['397', ['select_many 397']]);
  same('a search', await p.js(`[...document.querySelectorAll('.entities .row')].length`), 2);
  await p.js(`game.pageLine('search 主角')`); await p.step(3);
  same('a search for the group', await p.js(`[...document.querySelectorAll('.entities .row')].length`), 3);
  same('refused by the module', (await p.state()).refused, 0);
  check("names: a group's row folds and selects, a search finds it", wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));
  done('names', p);
}

async function numbers() {
  const p = await open(), field = `document.querySelector('.props .bar input')`;
  const at = (e) => p.js(`(() => { const r = ${e}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const key = async (name) => { for (const type of ['rawKeyDown', 'keyUp']) await p.send('Input.dispatchKeyEvent', { type, key: name, code: name, windowsVirtualKeyCode: { Enter: 13, Escape: 27 }[name] }); await p.step(3); };
  const words = (text) => p.send('Input.insertText', { text });
  const is = () => p.js(`(() => { const e = ${field}; return { value: e.value, hint: e.placeholder, wrong: e.hasAttribute('aria-invalid'), on: document.activeElement === e, off: e.disabled, mode: e.inputMode }; })()`);
  /** The lines that typing `text` for the chosen value sends. */
  const type = async (text, end = 'Enter') => { const n = (await p.lines()).length; await p.tapAt(...await at(field)); await words(text); await key(end); return (await p.lines()).slice(n).join(' | '); };
  const value = () => p.js(`document.querySelector('.props .cell.on b').textContent`);
  const wrong = [], same = (what, got, want) => { if (JSON.stringify(got) !== JSON.stringify(want)) wrong.push(`${what}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`); };

  await p.tap('x');
  for (const [text, line, shown] of [['2.5', 'set_body x 2.5', '2.50'], ['-3', 'set_body x -3', '-3.00'], ['1.234567', 'set_body x 1.234567', '1.23'], ['.5', 'set_body x 0.5', '0.50'], ['\uff11\uff0e\uff15', 'set_body x 1.5', '1.50'], ['\u22122', 'set_body x -2', '-2.00']]) {
    same(`x typed ${text}`, await type(text), line);
    same(`x shows`, [await value(), (await is()).value], [shown, shown]);
  }
  const hash = (await p.state()).hash;
  await p.line('undo'); await p.line('redo'); await p.step(3);
  same('undo and redo', (await p.state()).hash, hash);
  check('numbers: a position is typed, one line each, digits of both widths', wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));

  for (const text of ['abc', '1e3', '--2', '1,5', '0x10', 'NaN', '1e999', '9'.repeat(60)]) { same(`${text} sends`, await type(text), ''); same(`${text} stays, marked`, [(await is()).value, (await is()).wrong], [text, true]); }
  await p.tapAt(...await at(field)); await key('Escape');
  same('Escape', [(await is()).value, (await is()).wrong], ['-2.00', false]);
  same('nothing typed', [await type(''), (await is()).value], ['', '-2.00']);
  await p.tapAt(...await at(field)); await p.js(`${field}.value = ''; 1`); await key('Enter');
  same('emptied', [(await is()).value, (await is()).wrong], ['-2.00', false]);
  await p.tap('\u6469\u64e6');
  same('friction below 0', [await type('-0.1'), (await is()).wrong, (await is()).mode], ['', true, 'decimal']);
  await p.tap('\u8cea\u91cf');
  same('mass 0', [await type('0'), (await is()).wrong], ['', true]);
  same('mass', await type('0.001'), 'set_body mass 0.001');
  same('refused by the module', (await p.state()).refused, 0);
  check('numbers: what is no number or out of range sends nothing and stays to be put right', wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));

  // a tap elsewhere ends it with what is typed; what is chosen next gets nothing of it
  await p.tap('x');
  let n = (await p.lines()).length;
  await p.tapAt(...await at(field)); await words('4');
  await p.tap('y');
  same('a tap on y', (await p.lines()).slice(n), ['set_body x 4']);
  await p.tap('y');
  same('a second tap on the chosen value', (await is()).on, true);
  await key('Escape');
  n = (await p.lines()).length;
  await p.tapAt(...await at(field)); await words('7'); await p.tapAt(...await at(find('\u589e\u52a0')));
  same('a tap on + while typing', (await p.lines()).slice(n), ['set_body y 7', 'nudge_body y 0.50']);
  await p.tapAt(...await at(field)); await words('8'); n = (await p.lines()).length;
  await p.line('select 397');
  await p.step(3); await key('Enter');
  same('another body meanwhile', (await p.lines()).slice(n), ['select 397']);
  // several bodies with different values
  await p.line('select 396'); for (const h of [397, 398]) await p.line(`select ${h} add`);
  await p.tap('x');
  same('three that differ', [(await is()).value, (await is()).hint], ['', '\u2014']);
  same('three get one value', [await type('6'), await value()], ['set_body x 6', '6.00']);
  check('numbers: a tap elsewhere, another selection and several bodies', wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));

  await p.line('select 396'); await p.line('material_new typed pbr selection'); await p.step(3);
  await p.tap('\u7da0');
  const line = await type('0.25');
  same('green', /^material_set typed color \S+ 0\.25 \S+$/.test(line), true);
  same('green over 1', [await type('1.01'), (await is()).wrong], ['', true]);
  await p.tap('\u7c97\u7cd9\u5ea6'); same('roughness', await type('0.333'), 'material_set typed roughness 0.333');
  await p.tap('\u8cbc\u5716\u5c64');
  same('half a layer', [await type('1.5'), (await is()).wrong], ['', true]);
  same('layer', await type('2'), 'material_set typed layer 2');
  await p.tap('x'); await p.line('play'); await p.step(3);
  same('playing, not pinned', (await is()).off, true);
  await p.tap('x'); await p.tap('y'); await p.step(2);
  if ((await is()).off) await p.tap('y');
  same('playing, pinned', [(await is()).off, await type('9')], [false, 'set_body y 9']);
  await p.line('stop');
  same('refused by the module', (await p.state()).refused, 0);
  check('numbers: a material, and while playing', wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));
  done('numbers', p);
}

/** The handles over the selection (editor/gizmo.mojo): the bar's buttons are the page's, the handles the module's. */
async function handles() {
  const p = await open(), wrong = [], ui = async () => (await p.state()).ui;
  const press = async (text) => {
    const b = await p.js(`(() => { const e = [...document.querySelectorAll('.handles button')].find((x) => x.textContent === ${JSON.stringify(text)}); if (!e) return null; const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
    if (b) await p.tapAt(...b); else wrong.push(`no button ${text}`);
    await p.step(3);
  };
  for (const [button, word, dx, dy, want] of [['移動', 'move_x', 60, 0, /^move_selection -?[0-9.]+ 0 0$/], ['移動', 'move_ground', -50, 0, /^move_selection -?[0-9.]+ 0 -?[0-9.]+$/],
    ['旋轉', 'turn_y', 60, 0, /^turn_selection y -?[0-9]+$/], ['縮放', 'size_y', 0, -50, /^pull_side 396 -?y -?[0-9.]+$/], ['縮放', 'size_all', 60, 0, /^scale_selection [0-9.]+$/]]) {
    await press(button);
    const before = await p.state(), n = (await p.lines()).length, a = before.ui.handles.find((x) => x[0] === word);
    if (!a) { wrong.push(`no ${word}`); continue; }
    await p.drag([a[1] / 2, a[2] / 2], [a[1] / 2 + dx, a[2] / 2 + dy]);
    const sent = (await p.lines()).slice(n);
    if (sent.length !== 1 || !want.test(sent[0])) wrong.push(`${word}: ${sent.join(' | ')}`);
    if ((await p.state()).hash === before.hash) wrong.push(`${word}: nothing changed`);
    await p.line('undo'); await p.step(3);
    const back = await p.state();
    if (back.hash !== before.hash) wrong.push(`${word}: one undo does not bring it back`);
    if (JSON.stringify(back.ui.handles) !== JSON.stringify(before.ui.handles)) wrong.push(`${word}: the camera moved`);
  }
  await p.line('deselect 396'); await p.step(3);
  if ((await ui()).handles.length || await p.js(`[...document.querySelectorAll('.handles button')].some((e) => e.checkVisibility())`)) wrong.push('handles with nothing selected');
  check('handles: moved, turned and sized by a finger: one line and one undo step each, the camera still', wrong.length === 0, wrong.splice(0).slice(0, 5).join('; '));
  done('handles', p);
}

const parts = { taps, names, colour, numbers, handles, bars, sizes, hands, tools, frames, glide, mouse, mouse_scene, broken, ...listParts({ base, root, outDir, open, check, done, cost, changes, button, eachWindow }),
  ...sheetParts({ base, root, outDir, check, done, cost, stopwatch, PACE, PACE_MS, button, eachWindow }), ...tableParts({ base, root, outDir, check, done, cost, button, eachWindow }),
  ...graphParts({ base, root, outDir, check, done, cost, button, eachWindow }), ...lookParts({ base, root, outDir, check, done }), ...sideParts({ base, root, outDir, check, done, cost, button, eachWindow, record }), ...menuParts({ base, root, outDir, check, done, cost, button, eachWindow, record }) };
const todo = Object.entries(parts).filter(([name]) => !process.env.PARTS || process.env.PARTS.split(',').includes(name)), took = [];
await Promise.all(Array.from({ length: 6 }, async () => { // so many at a time: each has a Chrome or more, and with all at once 16 GB are not enough
  for (let one = todo.shift(); one; one = todo.shift()) {
    const [name, run] = one, t = Date.now();
    await run().catch((e) => check(`${name}: ${e.message}`, false));
    took.push([Math.round((Date.now() - t) / 1000), name]);
  }
}));
console.log(`  seconds: ${took.sort((a, b) => b[0] - a[0]).map(([s, name]) => `${name} ${s}`).join(', ')}`);
console.log(`editor_panel_check: ${failed} failed`);
process.exit(failed ? 1 : 0);
