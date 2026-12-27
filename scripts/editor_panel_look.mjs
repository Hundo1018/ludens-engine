// The parts of editor_panel_check.mjs for what lies on what, and for what is cut off, each in its own Chrome:
//   clear   a machine of 9 states and 16 transitions, a graph of 11 nodes and 13 wires: none runs under a card it does not join;
//           上視 lies on no point of a curve; the two values of an asset in the smallest window; the last line of a list fades out
//   behind  an open menu: nothing behind it can be reached; the milliseconds of the panels while playing
import { readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';
import { UNDER } from './editor_panel_lists.mjs';

const MACHINE = ['machine boss', ...['patrol', 'angry', 'phase2', 'down', 'flee', 'heal', 'rage', 'dead', 'stun'].map((n) => `state ${n}`),
  ...'patrol angry,angry phase2,angry patrol,phase2 down,down patrol,patrol down,flee phase2,rage patrol,dead angry,patrol dead,heal angry,angry heal,stun down,patrol stun,phase2 flee,stun flee'.split(',').map((l) => `go ${l} when on reset`)];
const GRAPH = ['graph_type animation', ...['clip', 'clip', 'blend2', 'blend_w', 'blend_w', 'clip', 'blend2', 'blend2', 'output', 'clip', 'blend2'].map((kind, i) => `graph_add ${i} ${kind}`),
  ...'0 2.a,1 2.b,2 3.a,0 3.b,3 4.a,1 4.b,4 6.a,5 6.b,6 7.a,0 7.b,7 8.pose,5 10.b,9 10.a'.split(',').map((w) => `graph_wire ${w.replace(' ', '.out ')}`)];
// Curves by the corners of the plot their points are in
const CURVES = { 'two points': [[0, 0], [4, 4]], 'the other two corners': [[4, 0], [0, 4]], 'a point in each corner': [[0, 0], [4, 0], [4, 4], [0, 4]], 'one point': [[1, 1]], ...Object.fromEntries([1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.6, 3, 3.5].map((w) => [`from corner to corner, ${w} to 1`, [[0, 0], [w, 1]]])), 'a row of six': [0, 1, 2, 3, 4, 5].map((x) => [x, 0]) };

/** `check`, `done` are editor_panel_check.mjs's own. */
export function lookParts({ base, root, outDir, check, done }) {
  const open = async (query = '', more = {}) => {
    const p = await openPage({ chrome: process.argv[2], url: `${base}/index.html?offscreen&manual&nomusic&scenefile=hall.scene${query}`, width: 844, height: 390, density: 2, phone: true, draw: false, ...more });
    for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
    await p.step(5);
    return p;
  };
  const run = async (p, lines) => { await p.js(`for (const l of ${JSON.stringify(lines)}) game.console(l)`); await p.step(3); };
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const menu = async (p, name) => { await press(p, 'more'); await p.tap(...await p.item(name)); await p.step(3); };
  const fit = async (p, w, h) => { await p.resize(w, h); await p.js(`dispatchEvent(new Event('resize'))`); await p.sleep(60); await p.step(3); };
  const count = (p, q) => p.js(`[...document.querySelectorAll('${q}')].filter((e) => e.getClientRects().length).length`);

  async function clear() {
    for (const query of ['', '&textscale=2']) {
      const p = await open(query), at = query ? ', text at 200 %' : '';
      await run(p, [...MACHINE.map((l, i) => `sheet_insert ${i} ${l}`), ...GRAPH]);
      await menu(p, '事件表');
      await p.js(`[...document.querySelectorAll('.page .row > button')].find((b) => b.getClientRects().length).click()`);
      await p.step(3);
      const states = await count(p, '.board:not(.cards) button'), machine = await p.js(UNDER('.board:not(.cards) path', '.board:not(.cards) button'));
      if (outDir) await p.shot(`${outDir}/clear_machine${query ? '_x2' : ''}.png`);
      check(`clear: no transition runs under a state it does not join${at}`, states === 9 && machine.length === 0, `${states} states; ${machine.slice(0, 4).join('; ')}`);
      if (!query) {
        const [low, first] = await p.js(`(() => { const list = document.querySelector('.board:not(.cards)').parentElement.getBoundingClientRect(), row = [...document.querySelectorAll('.page.sheet .row > button')].filter((e) => e.getClientRects().length && e.textContent.includes('→'))[0]; return [Math.min(list.bottom, innerHeight), row ? (row.querySelector('span,b') ?? row).getBoundingClientRect().bottom : 1e9]; })()`);
        check('clear: the first transition is in view under the picture of 9 states', first <= low, `it ends at ${Math.round(first)}, the list at ${Math.round(low)}`);
      }
      await press(p, 'close');
      await menu(p, '節點圖');
      const nodes = await count(p, '.cards button'), wires = await p.js(UNDER('.cards path', '.cards button'));
      if (outDir) await p.shot(`${outDir}/clear_graph${query ? '_x2' : ''}.png`);
      check(`clear: no wire runs under a node it does not join${at}`, nodes === 11 && wires.length === 0, `${nodes} nodes; ${wires.slice(0, 4).join('; ')}`);
      await press(p, 'close');
      const wrong = [];
      let had = 0;
      await menu(p, '路徑');
      for (const [w, h] of [[844, 390], [800, 280], [568, 320]]) for (const [name, points] of Object.entries(CURVES)) {
        await fit(p, w, h);
        await run(p, [...Array(had).fill('curve_delete 0'), ...points.map(([x, z]) => `curve_add ${10 * x} 0 ${10 * z}`)]);
        had = points.length;
        const [dots, on, shown, room] = await p.js(`(() => {
          const plot = document.querySelector('.curve .plot'), b = [...plot.querySelectorAll('button')].filter((e) => e.getClientRects().length), label = [...plot.children].find((e) => e.textContent === '上視'), r = label?.getBoundingClientRect(), dp = parseFloat(getComputedStyle(plot).getPropertyValue('--dp'));
          const there = !!label && label.checkVisibility({ visibilityProperty: true, opacityProperty: true });
          return [b.length, there ? b.filter((e) => [e, ...e.children].some((o) => { const q = o.getBoundingClientRect(); return q.width && q.left < r.right && q.right > r.left && q.top < r.bottom - 2 * dp && q.bottom > r.top + 2 * dp; })).length : 0, there, getComputedStyle(plot).visibility !== 'hidden']; })()`);
        if (dots !== had || on || (!shown && room && !/^a /.test(name))) wrong.push(`${w} x ${h}, ${name}: ${dots} points, ${on} under 上視, which is ${shown ? '' : 'not '}there`);
      }
      check(`clear: 上視 lies on no point${at}`, wrong.length === 0, wrong.join('; '));
      done(`clear${at}`, p);
    }
    const p = await open();
    const glb = readFileSync(new URL('assets/starter/src/humanoid.glb', root)).toString('base64');
    await p.js(`(() => { const b = Uint8Array.from(atob('${glb}'), (c) => c.charCodeAt(0)); window.showOpenFilePicker = async () => [{ getFile: async () => new File([b], 'hero.glb') }]; })()`);
    await press(p, 'import');
    for (let i = 0; i < 100 && !await count(p, '.asset .cell'); i++) { await p.step(); await p.sleep(30); }
    await fit(p, 800, 280);
    const cut = await p.js(`(() => { const low = document.querySelector('.asset .bar').getBoundingClientRect().top; return [...document.querySelectorAll('.asset .list .cell')].filter((e) => e.getClientRects().length).slice(0, 2).map((e) => Math.round(low - e.getBoundingClientRect().bottom)); })()`);
    check('clear: the two values of an asset are above the bar in 800 x 280', cut.length === 2 && cut.every((d) => d >= 0), `${cut}`);
    await press(p, 'close');
    await run(p, ['select 396']);
    await fit(p, 844, 390);
    await p.tap(380, 200);
    await p.step(3);
    const fade = () => p.js(`(async () => { await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))); const l = document.querySelector('.props .list'); return [l.scrollHeight - l.clientHeight - l.scrollTop > 1, getComputedStyle(l).getPropertyValue('--fade').trim()]; })()`);
    const first = await fade();
    await p.js(`document.querySelector('.props .list').scrollTop = 1e6`);
    const last = await fade();
    check('clear: the last line in view of 屬性 fades while there is more below', first[0] && parseFloat(first[1]) > 0 && !last[0] && parseFloat(last[1]) === 0, `${first}; at the end ${last}`);
    done('clear asset', p);
  }

  async function behind() {
    const p = await open();
    await p.tap(380, 200);
    await p.step(3);
    const heard = async () => (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored && n.role?.value === 'button').map((n) => n.name?.value ?? '');
    const before = await heard();
    await p.js(`document.querySelector('.top [aria-label="更多"], .top [data-id="more"]')?.focus()`);
    await press(p, 'more');
    const during = await heard(), up = await count(p, '.menu');
    check('behind: of what is behind a menu nothing is heard', up > 0 && before.includes('試玩') && !during.includes('試玩') && !during.includes('關閉'), `before ${before.length}, with the menu ${during.join(' | ')}`);
    await press(p, 'more');
    const after = await heard();
    check('behind: it is back when the menu has closed', `${after}` === `${before}`, `${after.length} of ${before.length}`);
    await press(p, 'close');
    await press(p, 'play');
    for (let i = 0; i < 95; i++) await p.step();
    await press(p, 'heat');
    for (let i = 0; i < 70; i++) await p.step();
    const times = await p.js(`document.querySelector('.page:not([hidden])') && [...document.querySelectorAll('.page')].filter((e) => e.getClientRects().length).map((e) => e.innerText).join(' ')`);
    check('behind: 效能 says what the panels took in a frame', /面板\s+\d+\.\d+/.test(times), times.slice(0, 200));
    done('behind', p);
  }
  return { clear, behind };
}
