// The parts of editor_panel_check.mjs for 路徑 and 節點圖 (editor/web/curve.mjs, graph.mjs), each in its own Chrome:
//   graph_taps     every step of tests/data/editor_graph_taps.txt, recorded when the module still drew these pages, changes the same
//   plot           fingers on a curve: what one takes, how a point follows it, what ends a drag; 200 points: ms per frame
//   many_nodes     a chain of 80 nodes and a graph of 500: every wire ends at its dots, ms per frame; names that are typed
//   told_graph     what a screen reader is told and can do, and what is off while playing
//   graph_windows  both pages in every window of the part `sizes`: the rules of the part `fits`, and the page shows what the module says
import { readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';
import { FITS } from './editor_panel_lists.mjs';

const RING = [[0, 0, 0], [4, 0, 1], [7, 1, 5], [3, 2, 9], [-4, 0, 7], [-6, 0, 2]].map((p) => `curve_add ${p.join(' ')}`);
const MIX = ['graph_type animation', ...['clip', 'clip', 'clip', 'blend2', 'blend_w', 'output', 'param', 'blend_w', 'clip'].map((kind, i) => `graph_add ${i} ${kind}`), 'graph_set 0 name run', 'graph_set 1 name walk',
  'graph_set 2 name crouch_idle_long_name', 'graph_set 6 name speed', 'graph_set 3 weight 0.3', 'graph_wire 0.out 3.a', 'graph_wire 1.out 3.b', 'graph_wire 3.out 4.a', 'graph_wire 2.out 4.b', 'graph_wire 6.v 4.weight', 'graph_wire 4.out 5.pose'];

// Where the page shows something else than the module says: a list of messages
const SHOWS = `(() => {
  const { page } = JSON.parse(game.pagePanel()).panel ?? {}, out = [];
  const root = page && document.querySelector('.page.' + page.is), seen = (e) => e.getClientRects().length > 0;
  if (!root || !seen(root)) return ['the page is not up'];
  const all = (q) => [...root.querySelectorAll(q)].filter(seen), text = (e) => e?.textContent ?? '', on = (b) => b.getAttribute('aria-pressed') === 'true';
  const same = (what, is, want) => { if (JSON.stringify(is) !== JSON.stringify(want)) out.push(what + ': ' + JSON.stringify(is) + ', not ' + JSON.stringify(want)); };
  const middle = (e) => { const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; };
  const near = (what, [x, y], [u, v]) => { if (Math.hypot(x - u, y - v) > 1) out.push(what + ' is at ' + [x, y].map(Math.round) + ', not ' + [u, v].map(Math.round)); };
  if (page.is === 'curve') {
    const c = page.curve, dots = all('.plot button');
    same('the title', all('h2').map(text), ['路徑']);
    same('the points', dots.map((b) => b.getAttribute('aria-label')), c.points.map((_, i) => '點 ' + (i + 1)));
    same('the chosen point', dots.findIndex(on), c.chosen);
    same('沒有點', all('.empty').length, +!c.points.length);
    same('the values', all('.grid .cell').map((b) => [text(b.querySelector('b')), on(b)]), c.values.map((v, i) => [v, i === c.axis]));
    same('the bar', all('.now b, .step b').map(text), c.points.length ? [c.values[c.axis], c.step] : []);
    const plot = root.querySelector('.plot'), r = plot.getBoundingClientRect(), ok = (p) => p.every((v) => v !== null && Math.abs(v) < 1e9);
    const [a, b] = [0, 1].map((k) => c.points.map((p, i) => [p, dots[i]]).filter(([p]) => ok(p)).sort(([p], [q]) => p[k] - q[k])).map((s) => [s[0], s.at(-1)]);
    if (plot.style.visibility !== 'hidden' && a[0]) { // x to the right and z down, neither stretched: the scale from the points that lie farthest apart
      const [far, metres] = [[a, 0], [b, 1]].map(([[p, q], k]) => [middle(q[1])[k] - middle(p[1])[k], q[0][k] - p[0][k]]).sort((s, t) => t[0] - s[0])[0], scale = metres > 0.01 ? far / metres : 0;
      if (scale) c.points.forEach((p, i) => { if (ok(p)) near('point ' + (i + 1), middle(dots[i]), [0, 1].map((k) => middle(a[0][1])[k] + (p[k] - a[0][0][k]) * scale)); });
      const line = root.querySelector('.plot path').getBoundingClientRect(), wide = parseFloat(getComputedStyle(root).getPropertyValue('--dp')) * 2;
      for (const d of dots) { const [x, y] = middle(d); if (c.points.length > 1 && c.points.length < 40 && (x < line.left - wide || x > line.right + wide || y < line.top - wide || y > line.bottom + wide)) out.push('the line misses a point'); }
    }
    if (plot.style.visibility !== 'hidden') dots.forEach((d, i) => { // whole: what lies outside the plot is cut off
      for (const e of [d, ...[...d.querySelectorAll('span')].filter(seen)]) {
        const q = e.getBoundingClientRect(), [x, y] = middle(d), half = e === d ? parseFloat(getComputedStyle(root).getPropertyValue('--dp')) * 12 : 0;
        const [left, right, top, low] = half ? [x - half, x + half, y - half, y + half] : [q.left, q.right, q.top, q.bottom];
        if (left < r.left - 1 || right > r.right + 1 || top < r.top - 1 || low > r.bottom + 1) out.push('point ' + (i + 1) + (half ? '' : "'s number") + ' is cut off at the edge of the plot');
      }
    });
    return out;
  }
  const g = page.graph;
  same('the title', all('h2').map(text), [g.name]);
  if (g.view === 'list') {
    const cards = all('.cards button');
    same('the nodes', cards.map((b) => [text(b.querySelector('b')), text(b.querySelector('small')), [...b.querySelectorAll('.ins > span')].map((e) => [text(e), ['', 'needed', 'free'].indexOf(e.className)]), on(b)]), g.nodes.map(([id, kind, value, , , ins]) => [kind, value, ins, id === g.chosen]));
    same('the buttons above', all('.more').map(text), [g.type, g.problems ? '問題 ' + g.problems : null].filter(Boolean));
    same('選擇類型', all('.main').length, +(g.type === null));
    same('沒有節點', all('.empty').length, +(g.type !== null && !g.nodes.length));
    const box = cards.map((b) => b.getBoundingClientRect());
    g.nodes.forEach(([, , , column, row], i) => g.nodes.forEach(([, , , c, r], j) => { if ((column < c && box[i].right > box[j].left) || (row < r && box[i].bottom > box[j].top)) out.push('card ' + i + ' lies on card ' + j); }));
    if (cards.length) {
      const m = root.querySelector('.cards path').getScreenCTM(), d = root.querySelector('.cards path').getAttribute('d') ?? '', wires = d.split('M').slice(1).map((w) => w.split(/[ C]/).map(Number));
      same('the wires', wires.length, g.links.length);
      wires.forEach((w, i) => {
        const [from, to, input] = g.links[i], put = (x, y) => [x * m.a + m.e, y * m.d + m.f];
        near('the start of wire ' + i, put(w[0], w[1]), middle(cards[from].querySelector('.out')));
        near('the end of wire ' + i, put(w.at(-2), w.at(-1)), middle(cards[to].querySelectorAll('.ins .port')[input]));
      });
      const feeds = new Set(g.links.map(([a]) => a));
      same('the outputs', cards.map((b) => { const e = b.querySelector('.out'); return !seen(e) ? 'none' : e.matches('.free') ? 'free' : 'fed'; }), g.nodes.map((n, i) => (n[6] ? 'free' : feeds.has(i) ? 'fed' : 'none')));
    }
  } else if (g.view === 'node') {
    const field = (b) => { const i = b.querySelector('input'); return i ? i.value || i.placeholder : text(b.querySelector('b')); };
    same('the values', all('.values .cell').map((b) => [text(b.querySelector('small')), field(b)]), [...g.inputs, ...g.params].map(([, name, value]) => [name, value ?? '未設']));
    same('the chosen one', all('.values .on small').map(text), g.params.filter(([key]) => key === g.chosen).map(([, name]) => name));
    same('the bar', all('.now b').map(text), g.params.filter(([key]) => key === g.chosen).map(([, , value]) => value));
  } else same('the rows', all('.row > button').map((b) => text(b.querySelector('span'))), g.rows.map(([, words]) => words));
  return out;
})()`;

/** `check`, `done`, `cost`, `button`, `eachWindow` are editor_panel_check.mjs's own. */
export function graphParts({ base, root, outDir, check, done, cost, button, eachWindow }) {
  const open = async (lines, page, { query = '', ...more } = {}) => {
    const p = await openPage({ chrome: process.argv[2], url: `${base}/index.html?offscreen&manual&nomusic&scenefile=hall.scene${query}`, density: 2, draw: false, ...more });
    for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
    await p.step(5); // the page's buttons come with the first frames
    const q = { ...p, tapAt: p.tap };
    await run(q, lines);
    if (page) await menu(q, page);
    return q;
  };
  const run = async (p, lines) => { for (let i = 0; i < lines.length; i += 100) { await p.js(`for (const l of ${JSON.stringify(lines.slice(i, i + 100))}) game.console(l)`); await p.step(2); } };
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const menu = async (p, name) => { await press(p, 'more'); const at = await p.item(name); if (!at) throw new Error(`no ${name} in the menu ${(await p.state()).ui.pop}: ${await p.js(`[...document.querySelectorAll('.menu')].map((m) => m.hidden + m.textContent).join()`)}`); await p.tapAt(...at); await p.step(3); };
  /** What `q`, an expression of `all(selector)`, finds: brought into view, and its middle. */
  const find = (p, q) => p.js(`(() => {
    const all = (q) => [...document.querySelectorAll('.page ' + q)].filter((e) => e.getClientRects().length), e = ${q};
    if (!e || e.disabled) return false;
    e.scrollIntoView({ block: 'nearest' });
    const r = e.getBoundingClientRect();
    return [r.x + r.width / 2, r.y + r.height / 2];
  })()`);
  const tap = async (p, q) => { const at = await find(p, q); if (at) await p.tapAt(...at); await p.step(3); return at; };
  const point = (i) => `all('.plot button')[${i}]`, card = (i) => `all('.cards button')[${i}]`, part = (i) => `all('.values .cell')[${i}]`, more = (name) => `all('.more').find((b) => b.textContent.startsWith('${name}'))`;
  const lines = (s) => s.journal.filter((l) => !/^tick /.test(l));
  const page = (p) => p.js('JSON.parse(game.pagePanel()).panel.page');

  const KEYS = ['panel', 'tab', 'curve_open', 'curve_points', 'curve_sel', 'graph_open', 'graph_mode', 'graph_nodes', 'graph_edges', 'check_open', 'pop'];
  async function graph_taps() {
    const values = (s) => ({ playing: s.playing, undo: s.can_undo, redo: s.can_redo, ...Object.fromEntries(KEYS.map((k) => [k, s.ui[k]])) });
    const round = (l) => (l.startsWith('curve_') ? l.replace(/-?\d+\.\d+(e-?\d+)?/g, (n) => { const v = String(Math.round(n * 1e4) / 1e4 + 0); return v.includes('.') ? v : `${v}.0`; }) : l);
    const changes = (a, b) => {
      const was = values(a), is = values(b), out = Object.keys(is).filter((k) => was[k] !== is[k]).map((k) => `${k} ${is[k]}`);
      out.push(...lines(b).slice(lines(a).length).map((l) => `"${round(l)}"`));
      if (JSON.stringify(a.ui.clicks) !== JSON.stringify(b.ui.clicks)) out.push(`(${b.ui.clicks.at(-1)})`);
      if (JSON.stringify(a.messages) !== JSON.stringify(b.messages)) out.push(`SAID ${b.messages.at(-1)}`);
      return out.join(', ');
    };
    const flows = [];
    for (const row of readFileSync(new URL('tests/data/editor_graph_taps.txt', root), 'utf8').split('\n')) {
      if (!row || row[0] === '#') continue;
      if (row === 'open') flows.push([]); else flows.at(-1).push(row);
    }
    await Promise.all(flows.map(async (steps, flow) => {
      const p = await open([]);
      let was = await p.state(), bad = 0;
      const say = (step, text) => { bad++; check(`graph_taps: flow ${flow + 1} \`${step}\``, false, text); };
      for (const row of steps) {
        const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, n = ''] = step.split(' ');
        const bar = (what) => p.js(`(() => { const b = ${what}; if (!b || b.disabled) return false; const r = b.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`).then(async (at) => { if (at) await p.tapAt(...at); return at; });
        let found = true;
        if (verb === '>') await run(p, [step.slice(2)]);
        else if (verb === 'menu') await menu(p, n);
        else if (verb === 'undo' || verb === 'redo') found = await bar(button('tools', verb === 'undo' ? '復原' : '重做'));
        else if (verb === 'play' || verb === 'stop') found = await bar(button('tools', verb === 'play' ? '試玩' : '停止'));
        else if (verb === 'rail') found = await bar(`[...document.querySelectorAll('.tools button')].filter((b) => b.getClientRects().length)[${n}]`);
        else if (verb === 'close') found = await bar(`[...document.querySelectorAll('.close button')].find((b) => b.getClientRects().length)`);
        else if (verb === 'point') found = await tap(p, point(n)); // off for a script while playing: a finger's part is in `plot`
        else found = await tap(p, { add: more('新增點'), del: more('刪除'), type: more('動畫'), problems: more('問題'), main: `all('.main')[0]`, axis: `all('.grid .cell')[${n}]`, step: `all('.step')[0]`,
          less: `all('.bar .sq')[0]`, more: `all('.bar .sq')[1]`, node: card(n), part: part(n), row: `all('.row > button')[${n}]` }[verb]);
        await p.step(3);
        const is = await p.state(), got = changes(was, is);
        was = is;
        if (got !== want || (!found && want)) say(step, `${found ? got : 'no such button'}, not ${want}`);
        else if (is.ui.curve_open || is.ui.graph_open) for (const t of await p.js(SHOWS)) say(step, t);
        if (bad > 3) break;
      }
      check(`graph_taps: flow ${flow + 1}: ${steps.length} steps change what they changed when the module drew the pages`, bad === 0);
      done(`graph_taps ${flow + 1}`, p);
    }));
  }

  async function plot() {
    const p = await open(RING, '路徑'), at = (i) => find(p, point(i)), dp = await p.js(`parseFloat(getComputedStyle(document.querySelector('.curve')).getPropertyValue('--dp'))`);
    const sent = async () => lines(await p.state()), curve = async () => (await page(p)).curve, shown = async (name) => { const t = await p.js(SHOWS); check(`plot: ${name}: the page shows it`, t.length === 0, t.join('; ')); };
    const move = async (from, to, n = 6) => { for (let i = 1; i <= n; i++) { await p.touch('touchMove', [[from[0] + (to[0] - from[0]) * i / n, from[1] + (to[1] - from[1]) * i / n]]); await p.step(1); } };
    await shown('six points');
    let a = await at(1), was = (await sent()).length, before = await curve();
    await p.touch('touchStart', [[a[0] + 9 * dp, a[1] - 7 * dp]]); await p.step(2);
    await p.touch('touchMove', [[a[0] + 11 * dp, a[1] - 6 * dp]]); await p.step(2);
    await p.touch('touchEnd', []); await p.step(3);
    let now = await curve();
    check('plot: a tap beside a point chooses it and moves nothing, though the thumb rolls', now.chosen === 1 && (await sent()).length === was && JSON.stringify(now.points) === JSON.stringify(before.points), JSON.stringify(now.points[1]));
    const start = [a[0] + 9 * dp, a[1] - 7 * dp], scale = ((await at(2))[0] - (await at(5))[0]) / 13;
    await p.touch('touchStart', [start]); await p.step(2);
    await move(start, [start[0] - 40 * dp, start[1] + 30 * dp]);
    await p.sleep(60); await p.step(2); // Chrome hands a move on with its next frame
    const under = await at(1);
    check('plot: a point follows the finger and keeps its distance from it', Math.hypot(under[0] - a[0] + 40 * dp, under[1] - a[1] - 30 * dp) < 1, `${under}, ${a}`);
    await p.touch('touchEnd', []); await p.step(3);
    now = await curve();
    check('plot: that is where the module has it, and its y stays', Math.abs(now.points[1][0] - 4 + 40 * dp / scale) < 0.02 && Math.abs(now.points[1][1] - 1 - 30 * dp / scale) < 0.02 && now.values[1] === '0.00', JSON.stringify([now.points[1], now.values]));
    await shown('after a drag');
    await press(p, 'undo');
    check('plot: one undo takes the drag back', JSON.stringify((await curve()).points) === JSON.stringify(before.points), JSON.stringify((await curve()).points[1]));

    a = await at(3);
    await p.touch('touchStart', [a]); await p.step(2);
    await move(a, [a[0] + 900 * dp, a[1] + 400 * dp]);
    await p.sleep(60); await p.step(2);
    let box = await p.js(`(() => { const r = document.querySelector('.curve .plot').getBoundingClientRect(); return [r.right, r.bottom]; })()`), end = await at(3);
    check('plot: a finger that leaves the plot takes the point to its edge', Math.hypot(end[0] - box[0] + 14 * dp, end[1] - box[1] + 14 * dp) < 1, `${end}, ${box}`);
    await p.touch('touchEnd', []); await p.step(3);
    await shown('a point at the edge');
    await press(p, 'undo');

    const ends = async (name, act, back) => { // the finger goes on after something else took the point away
      const b = await at(2);
      await p.touch('touchStart', [b]); await p.step(2);
      await move(b, [b[0] - 20 * dp, b[1]]);
      await act();
      await p.step(3);
      const n = (await sent()).length;
      await move([b[0] - 20 * dp, b[1]], [b[0] - 60 * dp, b[1] + 20 * dp]);
      const more = (await sent()).length - n;
      await p.touch('touchEnd', []); await p.step(3);
      check(`plot: ${name} under the finger ends the drag`, more === 0, `${more} lines after it`);
      await back?.();
      await shown(name);
    };
    await ends('the point deleted', () => run(p, ['curve_delete 2']), () => press(p, 'undo'));
    await ends('復原', () => press(p, 'undo'));
    await ends('試玩', () => press(p, 'play'), () => press(p, 'stop'));
    await ends('the page shut', () => press(p, 'close'), () => menu(p, '路徑'));

    a = await at(0);
    const b = await at(4);
    was = (await sent()).length;
    await p.touch('touchStart', [a]); await p.step(2);
    await p.touch('touchStart', [a, b]); await p.step(2);
    await p.touch('touchMove', [a, [b[0] + 30 * dp, b[1]]]); await p.step(2);
    await p.touch('touchEnd', []); await p.step(3);
    check('plot: a second finger moves nothing', (await curve()).chosen === 0 && (await sent()).length === was);
    await run(p, ['curve_add 3 0 9 4']); // where point 4 is
    await tap(p, point(3));
    check('plot: of two points at one place a finger takes the later one', (await curve()).chosen === 4, JSON.stringify(await curve()).replace(/"line.*?\]\],/, ''));
    await press(p, 'curve_pick 3');
    await tap(p, point(3));
    check('plot: or the chosen one of them, which is drawn on top', (await curve()).chosen === 3);
    await press(p, 'curve_pick 4');
    const empty = await p.js(`(() => { const r = document.querySelector('.curve .plot').getBoundingClientRect(); return [r.right - 12, r.bottom - 12]; })()`);
    await p.tapAt(...empty); await p.step(3);
    check('plot: a tap where no point is changes nothing', (await curve()).chosen === 4);
    await p.js(`document.querySelectorAll('.curve .plot button')[1].click()`); await p.step(3);
    check('plot: a screen reader can choose a point', (await curve()).chosen === 1);
    await run(p, ['curve_add 1000000000000 0 5']);
    await shown('a point 1e12 m away');
    const far = await at(7);
    await p.tapAt(far[0] - 8 * dp, far[1] - 8 * dp); await p.step(3);
    check('plot: it lies at the edge, where a finger can take it', (await curve()).chosen === 7);
    done('plot', p);

    const big = await open(Array.from({ length: 200 }, (_, i) => `curve_add ${(20 * Math.cos(i / 9) * (1 + i / 90)).toFixed(3)} 0 ${(20 * Math.sin(i / 9) * (1 + i / 90)).toFixed(3)}`), '路徑');
    for (const t of await big.js(SHOWS)) check('plot: 200 points', false, t);
    const from = await find(big, point(120));
    await big.touch('touchStart', [from]); await big.step(2);
    await big.js(`(() => { const real = game.pagePanel, said = [], i = JSON.parse(real()).panel.page.curve.chosen; for (let k = 0; k < 60; k++) { game.pageLine('drag ' + i + ' ' + k / 9 + ' ' + k / 7); game.step(1, false); said.push(real()); } window.runs = 0; window.__real = real; game.pagePanel = () => { real(); return said[runs++ % 60]; }; })()`);
    const ms = await cost(big, `window.shell.panel.poll(); document.querySelector('.panel').getBoundingClientRect();`, 1);
    await big.js('game.pagePanel = window.__real; 0');
    await big.touch('touchEnd', []);
    check('plot: one of 200 points dragged: at most 1 ms per frame', ms <= 1, ms.toFixed(3));
    done('plot of 200', big);
  }

  async function many_nodes() {
    const chain = ['graph_type animation', 'graph_add 0 clip', ...Array.from({ length: 78 }, (_, i) => [`graph_add ${i + 1} blend2`, `graph_wire ${i}.out ${i + 1}.a`]).flat(), 'graph_add 79 output', 'graph_wire 78.out 79.pose'];
    const p = await open(chain, '節點圖');
    const shows = async (name) => { const t = await p.js(SHOWS); check(`many_nodes: ${name}`, t.length === 0, t.slice(0, 4).join('; ')); };
    await shows('a chain of 80: every wire from its output to its input');
    await tap(p, card(79));
    check('many_nodes: the last of them is reached and opens', (await page(p)).graph.id === 79, JSON.stringify(await page(p)));
    await press(p, 'play');
    await p.js(`(() => { const real = game.pagePanel, said = []; for (let i = 0; i < 60; i++) { game.step(1, false); said.push(real()); } window.runs = 0; window.__real = real; game.pagePanel = () => { real(); return said[runs++ % 60]; }; })()`);
    const ms = await cost(p, `window.shell.panel.poll(); document.querySelector('.panel').getBoundingClientRect();`, 0.5);
    await p.js('game.pagePanel = window.__real; 0');
    check('many_nodes: while playing: at most 0.5 ms per frame', ms <= 0.5, ms.toFixed(3));
    await press(p, 'stop');
    await p.js(`game.pageLine('press page_back')`); await p.step(3);
    done('many_nodes', p);

    const q = await open(['graph_type animation', ...Array.from({ length: 500 }, (_, i) => `graph_add ${i} ${i % 5 ? 'clip' : 'blend2'}`), ...Array.from({ length: 100 }, (_, i) => `graph_wire ${5 * i + 1}.out ${5 * i}.a`)], '節點圖');
    const wrong = await q.js(SHOWS);
    check('many_nodes: 500 nodes in 4 columns', wrong.length === 0, wrong.slice(0, 4).join('; '));
    const up = await cost(q, `window.shell.panel.poll(); document.querySelector('.panel').getBoundingClientRect();`, 0.5);
    check('many_nodes: 500 nodes that stand still: at most 0.5 ms per frame', up <= 0.5, up.toFixed(3));
    const from = await find(q, card(499));
    await q.touch('touchStart', [from]); await q.step(2);
    await run(q, ['graph_remove 499']);
    await q.touch('touchEnd', []); await q.step(3);
    check('many_nodes: a finger on a node that goes away opens none', (await page(q)).graph.view === 'list');
    done('many_nodes 500', q);

    const t = await open(MIX, '節點圖'), names = async () => (await page(t)).graph, type = async (text) => { await tap(t, part(0)); await t.js(`document.activeElement.select?.()`); await t.send('Input.insertText', { text }); await t.step(2); };
    await tap(t, card(0));
    await type('跑 fast');
    let n = lines(await t.state()).length;
    await t.tapAt(...await t.js(`(() => { const r = ${button('tools', '節點圖')}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`)); await t.step(3);
    let g = await names(), s = await t.state();
    check('many_nodes: a name typed is kept by a tap on 節點圖, a space as _', g.view === 'list' && g.nodes[0][2] === '跑_fast' && lines(s).length === n + 1 && lines(s).at(-1) === 'graph_set 0 name 跑_fast', `${g.view}, ${lines(s).at(-1)}`);
    await tap(t, card(0));
    n = lines(s).length;
    await type('  ');
    await t.js('document.activeElement.blur()'); await t.step(3);
    await type('');
    await t.js('document.activeElement.blur()'); await t.step(3);
    await type('gone');
    await t.send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape' }); await t.step(3);
    const after = lines(await t.state()).slice(n);
    check('many_nodes: no name and one taken back with Esc set nothing', after.every((l) => l === 'graph_set 0 name __') && (await t.js(SHOWS)).length === 0, `${after}; ${await t.js(SHOWS)}`);
    for (const [name, act, back] of [['×', `[...document.querySelectorAll('.close button')].find((b) => b.getClientRects().length)`, 'close'], ['試玩', button('tools', '試玩'), 'stop']]) { // a screen reader's press: no finger, so nothing else leaves the field
      if ((await page(t))?.graph?.view !== 'node') { await menu(t, '節點圖'); if ((await page(t)).graph.view === 'list') await tap(t, card(0)); }
      await type(`by_${back}`);
      n = lines(await t.state()).length;
      await t.js(`(${act}).click()`); await t.step(3);
      const went = lines(await t.state()).slice(n);
      check(`many_nodes: a name typed is kept by a screen reader's ${name}`, went[0] === `graph_set 0 name by_${back}`, went.join('; '));
      if (back === 'stop') await press(t, 'stop');
    }
    done('many_nodes names', t);
  }

  async function told_graph() {
    const p = await open([...MIX, ...RING], '節點圖');
    const tree = async () => (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored).map((n) => ({ role: n.role?.value, name: n.name?.value ?? '', on: n.properties?.find((q) => q.name === 'pressed')?.value.value, off: n.properties?.find((q) => q.name === 'disabled')?.value.value }));
    const has = async (...names) => { const t = (await tree()).map((n) => n.name); return names.filter((n) => !t.includes(n)); };
    const say = async (name, ...names) => { const lacks = await has(...names); check(`told_graph: ${name}`, lacks.length === 0, `not there: ${lacks}`); };
    await say('each node, its value and the inputs that nothing feeds', '動畫片段，run', '混合 2 個，權重 0.3', '輸出');
    const lacks = (await tree()).filter((n) => /沒接（必接）/.test(n.name));
    check('told_graph: an input that has to be fed is said so', lacks.length > 0, JSON.stringify(lacks[0]));
    await tap(p, card(3));
    await say('a node: its inputs and its number', '輸入 a 動畫片段 run', '權重 0.3', '減少', '增加', '刪除');
    await press(p, 'play');
    const off = async (...names) => { const t = await tree(); return names.filter((n) => !t.some((m) => m.name === n && m.off)); };
    let not = await off('輸入 a 動畫片段 run', '減少', '增加', '刪除');
    check('told_graph: while playing they are off, and the page says why', not.length === 0 && (await tree()).some((n) => n.name === '試玩中' || n.role === 'status'), `on: ${not}`);
    await press(p, 'stop');
    await press(p, 'close');
    await menu(p, '路徑');
    await say('路徑: its points, values and buttons', '點 1', '點 6', 'x 0.00', '新增點', '刪除點', '步距 0.5');
    await press(p, 'play');
    not = await off('點 1', '減少', '增加', '新增點', '刪除點');
    check('told_graph: 路徑 while playing', not.length === 0, `on: ${not}`);
    done('told_graph', p);
  }

  async function graph_windows() {
    await eachWindow('graph_windows', async (q, label, w, h) => {
      const p = { ...q, tapAt: q.tapAt ?? q.tap }, wrong = [];
      if (!(await p.state()).ui.graph_nodes) await run(p, [...MIX, ...RING, 'curve_move 2 -1234.5 -1000.25 99999.99']);
      let n = 0;
      const look = async (name) => {
        await p.step(3); n++;
        for (const t of [...await p.js(FITS), ...await p.js(SHOWS)]) wrong.push(`${name}: ${t}`);
        if (outDir && (w === 844 || w === 568)) await p.shot(`${outDir}/graph_${label}${w}x${h}_${name}.png`);
      };
      await menu(p, '節點圖');
      await look('nodes');
      await tap(p, card(3)); await look('node');
      await tap(p, part(0)); await look('source');
      await press(p, 'close'); await menu(p, '節點圖');
      await tap(p, card(4)); await look('three_inputs');
      await press(p, 'close'); await menu(p, '節點圖');
      await tap(p, card(2)); await look('clip');
      await press(p, 'play'); await look('playing');
      await press(p, 'stop'); await press(p, 'close'); await menu(p, '節點圖');
      await tap(p, more('動畫')); await look('types');
      await press(p, 'close'); await menu(p, '路徑'); await look('curve');
      await tap(p, point(2)); await look('far');
      await press(p, 'play'); await look('curve_playing'); await press(p, 'stop');
      await press(p, 'close');
      check(`graph_windows: ${label}${w} x ${h}, the pages in ${n} states`, wrong.length === 0, [...new Set(wrong)].slice(0, 6).join('; '));
    });
    const p = await open([], '節點圖'), wrong = [];
    const look = async (name) => { for (const t of [...await p.js(FITS), ...await p.js(SHOWS)]) wrong.push(`${name}: ${t}`); if (outDir) await p.shot(`${outDir}/graph_${name}.png`); };
    await look('no_type');
    await run(p, ['graph_type animation']); await look('no_nodes');
    await press(p, 'close'); await menu(p, '路徑'); await look('no_points');
    check('graph_windows: with nothing in them', wrong.length === 0, wrong.slice(0, 6).join('; '));
    done('graph_windows empty', p);
  }

  return { graph_taps, plot, many_nodes, told_graph, graph_windows };
}
