// The 屬性 tab drawn by the module against the same tab drawn by the page (?panel=html, editor/web/panel.mjs): the same taps
// on the 413-body hall must send the same command lines and leave the same scene hash after every tap.
//
//   node scripts/editor_panel_check.mjs <chrome> <base url of build/editor-web> [<out-dir for pictures>]
//
// Taps are real touch events at each version's own controls. Exit 0 = every step equal.
import { mkdirSync, writeFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';

const [chrome, base, outDir] = process.argv.slice(2);
if (outDir) mkdirSync(outDir, { recursive: true });
const mid = ([x, y, w, h]) => [x + w / 2, y + h / 2];
const RED = 10, FIELDS = 10;

async function open(html) {
  const p = await openPage({ chrome, url: `${base}/index.html?offscreen&manual&nomusic&scenefile=hall.scene${html ? '&panel=html' : ''}`, density: 2 });
  for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
  if (html) for (let i = 0; i < 100 && !(await p.js('!!window.shell.panel')); i++) await p.sleep(50);
  const k = 2; // state().ui.rects are canvas pixels, taps are CSS pixels
  const inside = async (get) => { // scroll the module's list until the control is whole, as a finger would
    for (let i = 0; i < 12; i++) {
      const ui = (await p.state()).ui, r = get(ui);
      const close = ui.rects.close, bar = ui.rects.step[0] ?? [0, 700, 0, 0], top = close[1] + close[3];
      if (r && r[2] > 0 && r[1] >= top && r[1] + r[3] <= bar[1]) return mid(r).map((v) => v / k);
      const px = (ui.rects.panel[0] + ui.rects.panel[2] / 2) / k, down = !r || r[2] <= 0 || r[1] >= top;
      await p.drag([px, 230], [px, down ? 150 : 310]);
      await p.step(20);
    }
    throw new Error('control never came into view');
  };
  const old = {
    cell: (i) => (ui) => ui.rects.pins[i], minus: (ui) => bar(ui, 0), plus: (ui) => bar(ui, 1), step: (j) => (ui) => ui.rects.step[j],
    static: (ui) => ui.rects.fields[6], dynamic: (ui) => ui.rects.fields[7],
    prev: (ui) => ui.rects.material[0], next: (ui) => ui.rects.material[1], add: (ui) => ui.rects.material[2], kind: (ui) => ui.rects.material[3], del: (ui) => ui.rects.material[16],
  };
  let chosen = 0;
  const bar = (ui, way) => (chosen < FIELDS ? ui.rects.fields[2 * chosen + way] : ui.rects.material[4 + 2 * (chosen - RED) + way]);
  const css = { minus: '.bar .sq:first-child', plus: '.bar .sq:last-child', static: '.kind button:first-child', dynamic: '.kind button:last-child',
    prev: '.use .sq:first-child', next: '.use .sq:last-child', add: '.use + .grid button:nth-child(1)', kind: '.use + .grid button:nth-child(2)', del: '.use + .grid button:nth-child(3)' };
  const cellAt = [0, 1, 2, null, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]; // order of .cell buttons in the page's list
  async function tap(name, i = 0) {
    if (html) {
      await p.js('window.shell.panel.poll()');
      const sel = name === 'cell' ? null : name === 'step' ? `.bar .track button:nth-child(${i + 1})` : css[name];
      const find = name === 'cell' ? `[...document.querySelectorAll('.props button.cell')][${cellAt[i]}]` : `document.querySelector('.props ${sel}')`;
      const at = await p.js(`(() => { const e = ${find}; e.scrollIntoView({ block: 'nearest' }); const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
      await p.tap(...at);
    } else {
      const get = name === 'cell' || name === 'step' ? old[name](i) : old[name];
      const fixed = name === 'minus' || name === 'plus' || name === 'step';
      await p.tap(...(fixed ? mid(get((await p.state()).ui)).map((v) => v / k) : await inside(get)));
    }
    if (name === 'cell') chosen = i;
    await p.step(3);
  }
  return { p, tap, reset: () => { chosen = 0; } };
}

const cell = (i) => ['cell', i], step = (j) => ['step', j];
const SCRIPT = [ // a line for the console, or a control
  'select 396', ['plus'], ['plus'], ['minus'], cell(1), step(2), ['plus'], cell(2), step(0), ['minus'], cell(4), ['minus'], ['static'], ['dynamic'],
  cell(5), ['minus'], step(2), ['plus'], cell(6), ['plus'], ['minus'], cell(7), ['minus'], cell(8), ['plus'], cell(9), ['plus'], ['minus'],
  ['next'], ['prev'], ['prev'], ['add'], ['kind'], cell(10), ['minus'], ['minus'], cell(11), ['plus'], cell(12), ['minus'], cell(13), ['plus'], cell(14), ['plus'],
  cell(15), ['plus'], ['plus'], ['minus'], ['del'],
  'select 395', cell(0), ['plus'], ['minus'], // static: no mass
  'select 396', 'select 397 add', 'select 398 add', 'select 0 add', cell(0), ['plus'], cell(5), ['plus'], ['next'],
  'select 397', cell(0), 'play', cell(0), // the first cell(0) scrolls the module's list up before the clock runs ['plus'], ['plus'], cell(1), ['plus'], 'stop',
];
const a = await open(false), b = await open(true);
let bad = 0, taps = 0;
const both = async (f) => Promise.all([f(a), f(b)]);
await both(async (v) => { await v.p.line('select 396'); await v.p.step(3); const ui = (await v.p.state()).ui; if (!ui.panel) { await v.p.line('deselect 396'); await v.p.tap(378, 262); await v.p.step(3); } });
const first = await both(async (v) => (await v.p.state()).hash);
for (const s of SCRIPT) {
  const name = Array.isArray(s) ? s.join(' ') : s;
  await both(async (v) => { if (Array.isArray(s)) await v.tap(...s); else { await v.p.line(s); await v.p.step(3); } });
  if (Array.isArray(s)) taps++;
  const [x, y] = await both(async (v) => { const t = await v.p.state(); return { hash: t.hash, journal: JSON.stringify(t.journal), refused: t.refused }; });
  if (x.hash !== y.hash || x.journal !== y.journal || x.refused !== y.refused) {
    bad++;
    console.log(`DIFFERENT after ${name}\n  module ${x.hash} ${x.journal.slice(-160)}\n  page   ${y.hash} ${y.journal.slice(-160)}`);
    if (bad > 3) break;
  }
}
const lines = JSON.parse(await b.p.js('JSON.stringify(game.state().journal)'));
console.log(`editor_panel_check: ${taps} taps, ${lines.length} journal lines, ${bad} differences; start ${first.join(' ')}, end ${(await b.p.state()).hash}`);
if (outDir) {
  for (const s of ['select 396']) await both(async (v) => { await v.p.line(s); await v.p.step(5); });
  await a.p.shot(`${outDir}/props_module.png`);
}
// ms per frame with the tab up, no scene drawing: the module laying out its own tab, or the question plus the page's update.
// The two alternate, 7 rounds of 200 frames; the median round counts.
const cost = async (v, expr) => v.p.js(`(() => { const t = performance.now(); for (let i = 0; i < 200; i++) { ${expr} } return (performance.now() - t) / 200; })()`);
const ms = [[], []];
for (let r = 0; r < 7; r++) {
  ms[0].push(await cost(a, 'game.step(1, false)'));
  ms[1].push(await cost(b, 'game.step(1, false); window.shell.panel.poll()'));
}
const [m0, m1] = ms.map((v) => v.sort((x, y) => x - y)[3]);
console.log(`per frame, tab up: module ${m0.toFixed(3)} ms, page ${m1.toFixed(3)} ms, page - module ${(m1 - m0).toFixed(3)} ms`);
if (m1 - m0 > 1) bad++;
for (const v of [a, b]) { bad += v.p.problems.length; v.p.problems.forEach((t) => console.log('problem: ' + t)); v.p.close(); }
process.exit(bad ? 1 : 0);
