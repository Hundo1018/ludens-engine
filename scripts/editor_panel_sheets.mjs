// Parts of scripts/editor_panel_check.mjs: the 事件表, 狀態機 and 對話 pages (editor/web/sheet.mjs, board.mjs, rows.mjs).
//   sheets  every step of tests/data/editor_sheet_taps.txt, recorded when the module still drew them, changes the same
//   long    1,000 events, a section of 1,000 lines, a machine of 60 states and 300 transitions: at most 61 rows on the page, none
//           missing in view; ms per frame, also while 20 variables change
//   fields  a part that is typed in: one tap, what ends it, an input method, its keys; the keyboard of a phone does not cover it
//   lines   the open line stays open, and fingers press what they went down on, while lines come and go
//   live    while playing: the values, the states, the transitions, what cannot be pressed
//   heard   what a screen reader is told
//   shapes  every page in every window of the part `sizes`: the rules of the part `fits`, and the page shows what the module says
import { readFileSync } from 'node:fs';
import { FITS } from './editor_panel_lists.mjs';
import { openPage } from './editor_page.mjs';

const SHEET = `event 0 once
when tick_mod 1
do set hp 250
do set score 0
event 1
when touching @396 @406
when pressed fire
do add hp -12
do sound 3
event 2 once
when var score >= 10
do scene level2
do sound 7
event 3
when tick_mod 180
when in boss angry
do spawn_sphere spark 0 6 -7 0.2 1
event 4
when below @396 -4
do remove @396
do emit hero_fell
machine boss
state patrol
state angry
state phase2
state down
go patrol angry when var hp < 200
go angry phase2 when var hp < 120
go angry patrol when on calm
go phase2 down when var hp < 1`.split('\n');
export const TALK = `var gold = 5
=== greet
merchant: 歡迎，旅人。外面的火把還亮著嗎？
hero: 亮著，可是牆塌了一半。
merchant: 那就快點選吧。
* 買一把劍 ? gold >= 10 ~ gold += -10 -> bought
* 打聽首領的弱點 -> rumour
* 離開 -> END
=== bought
merchant: 好眼光。小心右邊的樓梯。
-> END
=== rumour
merchant: 牠生氣以後，會先往左邊衝。
-> greet`.split('\n');
// something changes every 10 ticks: hp goes down, the boss goes through its states, the door opens and shuts
const PLAY = `event 0 once
when tick_mod 1
do set hp 250
do set score 0
event 1
when tick_mod 10
do add hp -20
do add score 1
event 2 once
when var score >= 12
do emit calm
machine boss
state patrol
state angry
state phase2
state down
go patrol angry when var hp < 200
go angry phase2 when var hp < 120
go angry patrol when on calm
go phase2 down when var hp < 40
machine door
state shut
state open
go shut open when tick_mod 45
go open shut when tick_mod 45`.split('\n');

/** `n` events of 2 to 9 lines, then a machine of `states` states and `goes` transitions. */
function bigSheet(n, states, goes, vars = 0) {
  const out = [];
  for (let v = 0; v < vars; v += 1) out.push(...(v % 10 ? [] : [`event ${v / 10} `.trim(), 'when tick_mod 1']), `do add v${v} 1`);
  const base = Math.ceil(vars / 10);
  for (let i = 0; i < n; i++) {
    out.push(`event ${base + i}${i % 7 === 3 ? ' once' : ''}`);
    for (let j = 0; j < 1 + (i % 3); j++) out.push([`when tick_mod ${30 + i}`, `when var score${i % 40} >= ${i}`, `when below @${i % 400} -${1 + (i % 5)}`, `when touching @${i % 400} @${(i * 7) % 400}`][(i + j) % 4]);
    for (let j = 0; j < 1 + (i % 6); j++) out.push([`do add score${i % 40} ${i}`, `do sound ${i % 30}`, `do spawn_box b${i} 0 5 0 .4 .4 .4 1`, `do emit sig${i}`, `do velocity @${i % 400} 0 ${1 + (i % 9)} 0`][(i + j) % 5]);
  }
  if (states) {
    out.push('machine big');
    for (let i = 0; i < states; i++) out.push(`state st${i}`);
    for (let i = 0; i < goes; i++) out.push(`go st${i % states} st${(i * 5 + 1 + (i % states === (i * 5 + 1) % states ? 1 : 0)) % states} when var score${i % 40} >= ${i}`);
  }
  return out;
}
function bigTalk(lines) {
  const out = ['=== long'];
  for (let i = 0; i < lines; i++) out.push(i % 9 === 8 ? `~ met = ${i}` : `${['merchant', 'hero', 'guard'][i % 3]}: 第 ${i} 句：外面的火把還亮著嗎？牆塌了一半，我們得繞到左邊。`);
  out.push('-> END');
  return out;
}

// Where the page shows something else than the module says: a list of messages. A field marked wrong holds what was refused.
const SHOWS = `(() => {
  const { sheet } = JSON.parse(game.pagePanel()).panel.page, root = document.querySelector('.sheet'), out = [];
  const seen = (e) => e.getClientRects().length > 0, all = (q) => [...root.querySelectorAll(q)].filter(seen), texts = (q) => all(q).map((e) => e.textContent);
  const same = (what, is, want) => { if (JSON.stringify(is) !== JSON.stringify(want)) out.push(what + ': ' + JSON.stringify(is) + ', not ' + JSON.stringify(want)); };
  same('the title', sheet.name === null ? texts('h2')[0] : document.activeElement === root.querySelector('.title input') || root.querySelector('.title input[aria-invalid]') ? sheet.title : root.querySelector('.title input').value, sheet.title);
  const lists = all('.list');
  if (lists.length !== 1) out.push(lists.length + ' lists are up');
  const rows = all('.row > button');
  if (sheet.list) same('the rows', rows.filter((b) => sheet.list.rows.some(([key]) => String(key) === b.dataset.id)).map((b) => b.dataset.id), sheet.list.rows.map(([key]) => String(key)));
  if (sheet.view === 'list') sheet.list.rows.forEach(([key, a, b]) => {
    const e = rows.find((r) => r.dataset.id === String(key));
    if (Array.isArray(a)) same('event ' + key, [...e.querySelectorAll(':scope > span')].map((c) => [...c.children].map((l) => l.textContent)), [a, b.length ? b : ['—']].map((l) => l.map((t) => (typeof t === 'number' ? '+' + t : t))));
    else if (typeof key === 'number') same('block ' + key, e.querySelector('span').textContent, a);
  });
  if (sheet.view === 'block') {
    sheet.list.rows.forEach(([key, words]) => same('line ' + key, rows.find((r) => r.dataset.id === String(key)).querySelector('span').textContent, key === sheet.open?.id ? sheet.open.says : words));
    if (sheet.board) same('the states', texts('.board b'), sheet.board.states.map(([, name]) => name));
    const parts = [sheet.state, sheet.open].filter(Boolean).flatMap((o) => o.parts);
    same('the parts', all('.parts .cell').map((c, n) => [c.querySelector('small').textContent, ((i) => (i?.ariaInvalid ? parts[n]?.[3] : i ? i.value || i.placeholder : c.querySelector('b').textContent))(c.querySelector('input'))]), parts.map(([label, , , says]) => [label, says]));
  }
  if (sheet.view === 'pick') same('the names', texts('.pick button'), sheet.names);
  if (sheet.view === 'add') same('what there is to add', texts('.row span'), sheet.adds.map(([, words]) => words));
  return out;
})()`;

/** `check`, `done`, `cost`, `stopwatch`, `PACE`, `PACE_MS`, `button`, `eachWindow` are editor_panel_check.mjs's own. */
export function sheetParts({ base, root, outDir, check, done, cost, stopwatch, PACE, PACE_MS, button, eachWindow }) {
  const HALL = fetch(`${base}/hall.scene`).then((r) => r.text());
  const scene = async (sheet, talk = TALK) => (await HALL) + sheet.map((l, i) => `sheet.${i + 1} = ${l}\n`).join('') + talk.map((l, i) => `dialogue.${i + 1} = ${l}\n`).join('');
  const open = async (text, { query = '', ...more } = {}) => {
    const p = await openPage({ chrome: process.argv[2], url: `${base}/index.html?offscreen&manual&nomusic&scenefile=sheet.scene${query}`, density: 2, draw: false, files: { 'sheet.scene': text }, ...more });
    for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
    await p.step(5); // the page's buttons come with the first frames
    return { ...p, tapAt: p.tap };
  };
  const lines = (s) => s.journal.filter((l) => !/^tick /.test(l));
  /** What `q`, an expression of `all(selector)`, `row(n)` and `line(id)` on the page, finds: brought into view, and its middle. */
  const find = (p, q) => p.js(`(() => {
    const all = (q) => [...document.querySelectorAll('.page.sheet ' + q)].filter((e) => e.getClientRects().length), line = (id) => all('.row > button').find((b) => b.dataset.id === String(id));
    const row = (n) => { for (const g of all('.all > div')) { const rows = [...g.querySelectorAll('.row')], r = rows.find((e) => n + 1 === +e.getAttribute('aria-posinset')); if (r) return r.firstChild; n -= +(rows[0]?.getAttribute('aria-setsize') ?? 0); } };
    const e = ${q};
    if (!e) return false;
    e.scrollIntoView({ block: 'nearest' });
    const r = e.getBoundingClientRect();
    return [r.x + r.width / 2, r.y + r.height / 2];
  })()`);
  const tap = async (p, q) => { const at = await find(p, q); if (at) await p.tapAt(...at); await p.step(3); return at; };
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const menu = async (p, name) => { await press(p, 'more'); await p.tapAt(...await p.item(name)); await p.step(3); };
  const key = async (p, name, code, vk, more = {}) => { for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, key: name, code, windowsVirtualKeyCode: vk, ...(type === 'keyDown' ? more : {}) }); await p.step(1); } };
  const write = async (p, text) => { await key(p, 'a', 'KeyA', 65, { modifiers: 2, commands: ['selectAll'] }); await key(p, 'Backspace', 'Backspace', 8); if (text) { await p.send('Input.insertText', { text }); await p.step(3); } };
  const page = (p) => p.js(`JSON.parse(game.pagePanel()).panel.page.sheet`);
  const field = (p) => p.js(`(() => { const e = document.activeElement; return e.tagName === 'INPUT' ? e.getAttribute('aria-label') + '=' + e.value : ''; })()`);
  const frames = `await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))`;

  const KEYS = ['tool', 'panel', 'tab', 'strip', 'frozen', 'filter_open', 'heat_open', 'help_open', 'graph_open', 'sheet_open', 'table_open', 'check_open', 'sheet_mode', 'sheet_doc', 'sheet_lines', 'sheet_events', 'dialogue_lines', 'state_now_row', 'state_flash_row', 'breaks', 'break_line', 'break_frame', 'watch_text', 'pop'];
  async function sheets() {
    const values = (s) => ({ playing: s.playing, undo: s.can_undo, redo: s.can_redo, sel: s.selection.join(' '), ...Object.fromEntries(KEYS.map((k) => [k, s.ui[k]])) });
    const changes = (a, b) => {
      const was = values(a), is = values(b), out = Object.keys(is).filter((k) => was[k] !== is[k]).map((k) => `${k} ${is[k]}`);
      out.push(...lines(b).slice(lines(a).length).map((l) => `"${l}"`));
      if (a.refused !== b.refused) out.push(`REFUSED ${b.messages.at(-1)}`);
      return out.join(', ');
    };
    const flows = [], SCENES = { hall: scene(SHEET), play: scene(PLAY), none: HALL };
    for (const row of readFileSync(new URL('tests/data/editor_sheet_taps.txt', root), 'utf8').split('\n')) {
      if (!row || row[0] === '#') continue;
      if (row.startsWith('open ')) flows.push([row.slice(5), []]); else flows.at(-1)[1].push(row);
    }
    await Promise.all(flows.map(async ([name, steps], flow) => {
      const p = await open(await SCENES[name]);
      let was = await p.state(), bad = 0;
      for (const [i, row] of steps.entries()) {
        const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' '), n = Number(rest[0]), text = rest.slice(1).join(' ');
        const at = { scene: () => p.tapAt(...rest.map(Number)), '>': () => p.js(`(() => { try { game.console(${JSON.stringify(what)}); } catch { } })()`), frames: () => p.step(n),
          menu: async () => { const at = await p.item(what); return at && p.tapAt(...at); } }[verb];
        let typed = null;
        if (at) await at();
        else if (verb === 'top' || verb === 'tools') await p.tapAt(...await p.js(`(() => { const r = ${button(verb, what)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`));
        else {
          const found = await tap(p, { row: `row(${n})`, add: `row(${n})`, pick: `all('.pick button')[${n}]`, line: `all('.board button')[${n - 1}] ?? row(${n - 1} - all('.board button').length)`, part: `all('.parts .cell')[${n}]`, type: `all('.parts .cell')[${n}]`,
            leave: `all('.parts .cell')[${n}]`, title: `all('.title')[0]`, 'title-leave': `all('.title')[0]`, delete: `all('.parts .act.red')[${n || 0}]`, 'delete-all': `all('.remove')[0]`, action: `all('.more')[0]`, break: what ? `all('.parts .stop').at(-1)` : `all('.more')[0]` }[verb]);
          typed = /^title/.test(verb) ? what : /^(type|leave)$/.test(verb) ? text : null;
          if (found && typed !== null && (typed || verb !== 'title')) { await write(p, typed); if (!/leave/.test(verb)) await key(p, 'Enter', 'Enter', 13); }
          if (!found) was = { ...was, refused: -1, messages: ['no such button'] };
        }
        await p.step(3);
        const is = await p.state(), got = changes(was, is);
        const held = typed !== null && !/leave/.test(verb) && got.includes('REFUSED') ? await p.js(`[...document.querySelectorAll('.sheet input[aria-invalid]')].map((e) => e.value)`) : null;
        if (held && !held.includes(typed)) { bad++; check(`sheets: step ${i + 1} of flow ${flow + 1} \`${step}\` keeps what was refused`, false, `${held}`); }
        was = is;
        if (got !== want) { check(`sheets: step ${i + 1} of flow ${flow + 1} \`${step}\``, false, `${got}, not ${want}`); if (++bad > 3) break; }
        if (verb !== 'leave' && verb !== 'title-leave' && is.ui.sheet_open && await p.js(`!!document.querySelector('.page.sheet:not([hidden])') && !document.querySelector('.panel').hidden && document.activeElement.tagName !== 'INPUT'`)) for (const t of await p.js(SHOWS)) { check(`sheets: after step ${i + 1} of flow ${flow + 1} \`${step}\``, false, t); if (++bad > 3) break; }
      }
      check(`sheets: ${steps.length} steps in \`${name}\` change what they changed when the module drew the pages`, bad === 0, was.hash);
      done('sheets', p);
    }));
  }

  /** From the top of the list down in view: what is where no row, heading or other part is. */
  const GAPS = `(() => {
    const l = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length), a = l.querySelector('.all').getBoundingClientRect(), r = l.getBoundingClientRect(), out = [];
    for (let y = Math.max(r.top, a.top) + 3; y < Math.min(r.bottom, innerHeight, a.bottom) - 3; y += 9) { const e = document.elementFromPoint(r.left + r.width / 2, y); if (!e?.closest('.row, h3')) out.push(Math.round(y - a.top)); }
    return out;
  })()`;
  async function long() {
    const big = async (name, text, go, limit = 0.5) => {
      const p = await open(text, { phone: true });
      await go(p);
      const up = await cost(p, 'game.step(1, false);', limit), info = await p.js(`(async () => {
        const l = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length); let most = 0; const gaps = [];
        for (let i = 0; i <= 40; i++) { l.scrollTop = (l.scrollHeight - l.clientHeight) * ((i * 17) % 41) / 40; ${frames}; game.step(1, false); most = Math.max(most, l.querySelectorAll('.row').length); gaps.push(...${GAPS}); }
        return { most, gaps: gaps.length, high: Math.round(l.scrollHeight) };
      })()`);
      check(`long: ${name}: at most 61 rows on the page, none missing in 41 places`, info.most <= 61 && info.gaps === 0, JSON.stringify(info));
      const wrong = await p.js(SHOWS);
      check(`long: ${name}: the page shows what the module says`, wrong.length === 0, wrong.slice(0, 3).join('; '));
      check(`long: ${name}: at most ${limit} ms per frame`, up <= limit, up.toFixed(3));
      // a flick by a finger
      const box = await p.js(`(() => { const r = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length).getBoundingClientRect(); return [r.x + r.width / 2, r.y, r.bottom]; })()`);
      await p.js(`[...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length).scrollTop = 0`);
      await p.sleep(100);
      const seen = p.js(`(async () => { let bad = 0, n = 0; const t0 = performance.now(); while (performance.now() - t0 < 1500) { await new Promise((r) => requestAnimationFrame(r)); game.step(1, false); n++; bad += ${GAPS}.length > 0; } return [bad, n]; })()`);
      const at = box[2] - 30;
      await p.touch('touchStart', [[box[0], at]]);
      for (let i = 1; i <= 6; i++) { await p.touch('touchMove', [[box[0], at - i * 38]]); await p.sleep(12); }
      await p.touch('touchEnd', []);
      const [bad, n] = await seen;
      check(`long: ${name}: no row is missing in a frame of a flick`, bad === 0, `${n} frames`);
      done(`long ${name}`, p);
    };
    await big('1,000 events', await scene(bigSheet(1000, 0, 0)), (p) => menu(p, '事件表'));
    await big('a section of 1,000 lines', await scene(SHEET, bigTalk(1000)), async (p) => { await menu(p, '對話'); await tap(p, 'row(0)'); });
    await big('60 states, 300 transitions', await scene(bigSheet(0, 60, 300)), async (p) => { await menu(p, '事件表'); await tap(p, 'row(0)'); });
    // while playing: what the page adds to a frame when 20 variables change in each
    const p = await open(await scene(bigSheet(0, 0, 0, 20)));
    const least = [Infinity, Infinity];
    await menu(p, '事件表');
    const batch = await stopwatch(p);
    let pace = Infinity;
    for (let k = 0; k < 10; k++) for (const shut of [0, 1]) {
      await press(p, 'play');
      if (shut) await press(p, 'close');
      await p.step(60);
      pace = Math.min(pace, await batch(PACE));
      least[shut] = Math.min(least[shut], await batch('game.step(1, false);', 120));
      await press(p, 'stop');
      if (shut) await menu(p, '事件表');
    }
    const adds = least[0] - least[1], slower = Math.max(1, pace / PACE_MS); // as in cost(): the limit is for the machine it was set on
    check('long: 20 variables that change in every frame add at most 0.6 ms to it', adds / slower <= 0.6,
      `${(adds / slower).toFixed(3)}, ${adds.toFixed(3)} ms here, the pace ${slower.toFixed(2)}`);
    done('long variables', p);
  }

  async function fields() {
    const p = await open(await scene(SHEET), { phone: true });
    await menu(p, '事件表');
    await tap(p, 'row(1)');
    await tap(p, 'row(2)'); // hp 減 12
    const before = lines(await p.state()).length, since = async () => lines(await p.state()).slice(before);
    await tap(p, `all('.parts .cell')[1]`);
    check('fields: one tap on a part and it is typed in', (await field(p)) === '數值=-12', await field(p));
    for (const [name, code, vk] of [['x', 'KeyX', 88], ['z', 'KeyZ', 90], [' ', 'Space', 32], ['ArrowLeft', 'ArrowLeft', 37], ['Delete', 'Delete', 46]]) await key(p, name, code, vk, name.length === 1 ? { text: name } : {});
    check('fields: keys that are shortcuts elsewhere stay in it', (await since()).length === 0 && /^數值=/.test(await field(p)), `${await field(p)}; ${await since()}`);
    await write(p, '-7');
    await key(p, 'Escape', 'Escape', 27);
    const back = await p.js(`document.querySelector('.page.sheet .open .cell:nth-child(2) input').value`);
    check('fields: Esc takes it back', (await since()).length === 0 && (await field(p)) === '' && back === '-12', `${back}; ${await since()}`);
    await tap(p, `all('.parts .cell')[1]`);
    await write(p, '-7');
    await key(p, 'Enter', 'Enter', 13);
    await tap(p, `all('.parts .cell')[1]`);
    await write(p, '-8');
    await tap(p, `all('.parts .cell')[0]`); // another field
    check('fields: Enter and a tap on another field take it, once', `${await since()}` === 'sheet_replace 7 do add hp -7,sheet_replace 7 do add hp -8' && /^變數=/.test(await field(p)), `${await since()}; ${await field(p)}`);
    // an input method: a phone composes Latin words too
    await p.send('Input.imeSetComposition', { text: '', selectionStart: 0, selectionEnd: 0 });
    await key(p, 'a', 'KeyA', 65, { modifiers: 2, commands: ['selectAll'] });
    await p.send('Input.imeSetComposition', { text: 'mana', selectionStart: 4, selectionEnd: 4 });
    const half = (await since()).length;
    await tap(p, 'row(3)');
    check('fields: a word the input method has not finished is kept by a tap elsewhere, and that tap counts', half === 2 && (await since()).at(-1) === 'sheet_replace 7 do add mana -8' && (await page(p)).open.says === '播放音效', `${await since()}; ${(await page(p)).open?.says}`);
    // ... but bopomofo is no word: it goes, whatever is tapped, and what stood before it stays
    const compose = async (text) => { for (let n = 1; n <= text.length; n++) await p.send('Input.imeSetComposition', { text: text.slice(0, n), selectionStart: n, selectionEnd: n }); };
    const halves = [];
    for (const [where, q] of [['a row', 'row(2)'], ['another field', `all('.parts .cell')[1]`], ['the title', `all('.title')[0]`]]) {
      if (!(await page(p)).open || (await page(p)).open.row !== 2) await tap(p, 'row(2)');
      await tap(p, `all('.parts .cell')[0]`);
      await write(p, `血${halves.length}`);
      await compose('ㄑㄧ');
      const typing = await field(p);
      await tap(p, q);
      halves.push([where, typing === `變數=血${halves.length}ㄑㄧ`, (await since()).at(-1)].join());
    }
    check('fields: unfinished bopomofo is not kept', halves.join('; ') === 'a row,true,sheet_replace 7 do add 血0 -8; another field,true,sheet_replace 7 do add 血1 -8; the title,true,sheet_replace 7 do add 血2 -8', halves.join('; '));
    if (await field(p)) await key(p, 'Escape', 'Escape', 27);
    await tap(p, 'row(3)');
    // a refusal
    await tap(p, `all('.parts .cell')[0]`);
    await write(p, 'abc');
    await key(p, 'Enter', 'Enter', 13);
    const held = `(() => { const n = document.querySelector('.page.sheet .title small'), e = document.querySelector('.page.sheet .open input'); return [n.textContent, e.value, e.ariaInvalid]; })()`;
    const says = await p.js(held);
    check('fields: a refused text stays in its field, marked, and the reason is under the title', /./.test(says[0]) && says[1] === 'abc' && says[2] === 'true', `${says}`);
    await tap(p, `all('.parts .cell')[0]`);
    const again = await field(p), asked = (await p.state()).refused;
    await key(p, 'Enter', 'Enter', 13);
    check('fields: it is there to go on with, and is not asked again as it is', again.endsWith('=abc') && (await p.state()).refused === asked && (await p.js(held))[1] === 'abc', `${again}, ${(await p.state()).refused - asked}`);
    await tap(p, `all('.parts .cell')[0]`);
    await key(p, 'Escape', 'Escape', 27);
    const old = await p.js(held);
    check('fields: Esc brings the old one back', old[1] === '3' && old[2] === null, `${old}`);
    await tap(p, `all('.parts .cell')[0]`);
    await write(p, 'abc');
    await key(p, 'Enter', 'Enter', 13);
    await tap(p, `all('.parts .cell')[0]`);
    await write(p, '4');
    await key(p, 'Enter', 'Enter', 13);
    const right = await p.js(held);
    check('fields: put right, the mark goes', right[0] === '' && right[1] === '4' && right[2] === null, `${right}`);
    await p.line('undo');
    // the keyboard covers the lower half
    const room = await p.js(`(async () => { const l = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length), e = l.querySelector('.open input'); document.activeElement.blur(); l.scrollTop = 0; ${frames}; return [e.getBoundingClientRect().top - l.getBoundingClientRect().top, innerHeight]; })()`);
    await tap(p, `all('.parts .cell')[0]`);
    const where = await p.js(`(() => { const r = document.activeElement.getBoundingClientRect(); return [Math.round(r.top), Math.round(r.bottom), innerHeight]; })()`);
    check("fields: the field that is typed in is above a phone's keyboard, which covers 60 % of the window", where[1] <= 0.4 * where[2] + 1, `${where}, it was ${Math.round(room[0])} px down the list`);
    const top = `[...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length)`;
    await key(p, 'Escape', 'Escape', 27);
    const still = await p.js(`(async () => { const l = ${top}, at = l.scrollTop; ${frames}; const one = l.scrollTop; l.scrollTop = 0; ${frames}; ${frames}; return [at, one, getComputedStyle(l).getPropertyValue('--room'), l.scrollHeight - l.clientHeight]; })()`);
    check('fields: leaving it moves nothing, and scrolling back takes the room away', still[0] === still[1] && parseFloat(still[2]) === 0, `${still}`);
    // another finger deletes the line that is typed in
    await tap(p, `all('.parts .cell')[0]`);
    await write(p, '9');
    const { refused } = await p.state(), count = lines(await p.state()).length;
    const { open: line } = await page(p);
    await press(p, `sheet_delete ${line.id}`);
    check('fields: a line that goes away while it is typed in is only deleted', lines(await p.state()).slice(count).join() === 'sheet_delete 8' && (await field(p)) === '' && (await p.state()).refused === refused, `${lines(await p.state()).slice(count)}`);
    done('fields', p);
  }

  async function fingers() {
    const p = await open(await scene(SHEET), { phone: true });
    await menu(p, '事件表');
    await tap(p, 'row(1)');
    await tap(p, 'row(1)'); // 按下 fire
    const { open: was } = await page(p), id = was.id;
    await p.line('sheet_insert 5 when exists @0');
    await p.step(5);
    const now = await page(p);
    check('lines: the open line stays open when one comes in above it', now.open?.id === id && now.open.row === was.row + 1, JSON.stringify(now.open));
    // a finger on a row while another line comes in above: it moves, and lifting presses the line it went down on or none
    const at = await find(p, 'row(4)'), target = (await page(p)).list.rows[4][0];
    await p.touch('touchStart', [at]);
    await p.line('sheet_insert 5 when exists @1');
    await p.step(3);
    await p.touch('touchEnd', []);
    await p.step(3);
    const got = (await page(p)).open?.id;
    check('lines: a finger on a row that moves presses that row or none', got === target || got === id, `down on ${target}, open ${got}`);
    // its line goes away
    const at2 = await find(p, 'row(0)'), kept = (await page(p)).open?.id;
    await p.touch('touchStart', [at2]);
    await p.line('sheet_delete 5');
    await p.step(3);
    const n = lines(await p.state()).length;
    await p.touch('touchEnd', []);
    await p.step(3);
    check('lines: a finger on a row that goes away presses nothing', (await page(p)).open?.id === kept && lines(await p.state()).length === n, `open ${(await page(p)).open?.id}`);
    // the page under a finger is another one when it lifts
    const at3 = await find(p, 'row(1)');
    await p.touch('touchStart', [at3]);
    await press(p, 'to_sheet');
    await p.touch('touchEnd', []);
    await p.step(3);
    check('lines: nor does one whose page went away', (await page(p)).view === 'list', (await page(p)).view);
    done('lines', p);
  }

  async function live() {
    const p = await open(await scene(PLAY));
    await menu(p, '事件表');
    await press(p, 'play');
    const wrong = [], seen = new Set();
    for (let i = 0; i < 60; i++) {
      await p.step(5);
      const { now, list } = await page(p), shown = await p.js(`[...document.querySelectorAll('.page.sheet .rows .row > button')].filter((b) => b.getClientRects().length).map((b) => [b.dataset.id, b.querySelector(':scope > small')?.textContent ?? ''])`);
      const vars = list.rows.filter(([k]) => typeof k === 'string');
      now.vars.forEach(([v], j) => { const is = shown.find(([k]) => k === vars[j][0])?.[1]; if (is !== String(v)) wrong.push(`${vars[j][0]} ${is}, not ${v}`); });
      now.states.forEach(([k, v]) => { seen.add(v); const is = shown.find(([key]) => key === String(k))?.[1]; if (is !== v) wrong.push(`machine ${is}, not ${v}`); });
    }
    const q = await open(await scene(bigSheet(0, 0, 0, 20))); // more variables than fit: those in view are right in every frame, the others soon
    await menu(q, '事件表');
    await press(q, 'play');
    const off = (inView) => q.js(`(() => { const l = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length), box = l.getBoundingClientRect(), { now, list } = JSON.parse(game.pagePanel()).panel.page.sheet, bad = []; let i = 0, looked = 0;
      for (const [key] of list.rows) { if (typeof key !== 'string') continue; const v = now.vars[i++][0], b = [...l.querySelectorAll('.row > button')].find((b) => b.dataset.id === key), r = b.getBoundingClientRect(); if (${inView} && (r.bottom <= box.top || r.top >= box.bottom)) continue; looked++; const is = b.querySelector(':scope > small')?.textContent; if (is !== String(v)) bad.push(key + ' ' + is + ', not ' + v); }
      return [looked, bad]; })()`);
    const looks = [];
    for (let i = 0; i < 40; i++) {
      await q.js(`(async () => { const l = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length); l.scrollTop = (l.scrollHeight - l.clientHeight) * ${(i * 7) % 11} / 10; await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))); })()`);
      if (i % 2) await q.step(1);
      looks.push(await off(true));
    }
    await q.sleep(400);
    const rest = await off(false);
    check('live: 20 variables: those in view are right wherever the list is, and all of them soon after', looks.every(([n, bad]) => n > 0 && !bad.length) && rest[0] === 20 && !rest[1].length, `${looks.find(([, bad]) => bad.length)?.[1].slice(0, 3)}; ${rest}`);
    done('live variables', q);
    check('live: in each of 60 looks the variables and the states are those of the module', wrong.length === 0 && seen.size >= 5, `${[...seen]}; ${wrong.slice(0, 3)}`);
    await tap(p, 'row(4)'); // the door: it changes every 45 ticks
    const cards = [];
    let lit = 0;
    for (let i = 0; i < 40; i++) {
      await p.step(4);
      const { now } = await page(p), is = await p.js(`(() => { const b = [...document.querySelectorAll('.page.sheet .board button')]; return { now: b.findIndex((e) => e.classList.contains('now')), said: b.map((e) => e.querySelector('small').textContent).join(), lit: [...document.querySelectorAll('.page.sheet .row')].filter((e) => e.getClientRects().length).findIndex((e) => e.classList.contains('lit')), went: !!document.querySelector('.page.sheet .went').getAttribute('d'), can: b.some((e) => !e.disabled) || !document.querySelector('.page.sheet .remove').disabled || !document.querySelector('.page.sheet .title input').disabled }; })()`);
      lit += is.lit >= 0;
      if (is.now !== now.state || is.lit !== now.went || is.went !== now.went >= 0 || is.can) cards.push(JSON.stringify([is, now]));
    }
    check('live: the picture shows the state it is in and the transition it took; nothing there can be changed', cards.length === 0 && lit > 0 && lit < 40, `lit in ${lit} of 40; ${cards.slice(0, 2)}`);
    await press(p, 'stop');
    const after = await p.js(`[[...document.querySelectorAll('.page.sheet .now, .page.sheet .lit')].filter((e) => e.getClientRects().length).map((e) => e.className).join(' '), document.querySelector('.page.sheet .title small').textContent, document.querySelector('.page.sheet .went').getAttribute('d')]`);
    await press(p, 'to_sheet');
    await press(p, 'play');
    const can = `[...document.querySelectorAll('.page.sheet .rows .row > button')].filter((b) => b.getClientRects().length).map((b) => +!b.disabled).join('')`;
    await tap(p, 'row(1)');
    const event = await p.js(can);
    await press(p, 'to_sheet');
    await tap(p, 'row(4)');
    const machine = await p.js(can);
    await press(p, 'stop');
    check('live: the lines of an event cannot be pressed, a transition can: it has a breakpoint', event === '000' && machine === '11' && await p.js(can) === '11', `${event} ${machine}`);
    check('live: 停止 takes all of that away', `${after}` === ',,', `${after}`);
    done('live', p);
  }

  /** A state that is chosen stays in view, with as much of its fields as there is room for. */
  async function board() {
    const wrong = [];
    for (const [states, at, width, height] of [[12, 1, 844, 390], [20, 9, 844, 390], [60, 2, 844, 390], [60, 58, 844, 390], [4, 1, 568, 320]]) {
      const p = await open(await scene(bigSheet(0, states, states)), { width, height });
      await menu(p, '事件表');
      await tap(p, 'row(0)');
      await tap(p, `all('.board button')[${at}]`);
      const [top, bottom, from, to, field] = await p.js(`(() => { const r = (q) => document.querySelector('.page.sheet ' + q).getBoundingClientRect(), l = document.querySelector('.page.sheet .board').parentNode.getBoundingClientRect(); return [r('.board .on').top, r('.board .on').bottom, l.top, Math.min(l.bottom, innerHeight), r('.parts').top]; })()`);
      if (top < from - 0.5 || bottom > to + 0.5) wrong.push(`${states} states, the ${at + 1}th at ${width} x ${height}: ${Math.round(top)} to ${Math.round(bottom)}, the list ${Math.round(from)} to ${Math.round(to)}, its fields at ${Math.round(field)}`);
      if (states === 60 && at === 58 && field > to - 56) wrong.push(`its fields fit and are at ${Math.round(field)}`);
      done(`board ${states}`, p);
    }
    check('board: the chosen state stays in view', wrong.length === 0, wrong.join('; '));
  }

  async function heard() {
    const p = await open(await scene(SHEET));
    await menu(p, '事件表');
    const names = async (role) => (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored && n.role?.value === role).map((n) => n.name?.value ?? '');
    const events = await names('button');
    check('heard: an event is read as what has to hold and what it does', events.includes('膠囊 396 碰到 膠囊 406、按下 fire：hp 減 12、播放音效 3'), events.filter((n) => /：/.test(n)).join(' | '));
    check('heard: the page and its title', (await names('tabpanel')).includes('事件表') && (await names('heading')).includes('事件表'), `${await names('heading')}`);
    await tap(p, 'row(1)');
    await tap(p, 'row(2)');
    const row = await p.js(`(() => { const r = document.querySelector('.page.sheet .open'); return [r.getAttribute('role'), r.getAttribute('aria-posinset'), r.getAttribute('aria-setsize'), r.parentNode.getAttribute('aria-label'), r.firstChild.getAttribute('aria-expanded')].join(); })()`);
    check('heard: the open line is the first of two in 動作', row === 'listitem,1,2,動作,true', row);
    check('heard: a part by its name, the first line as 標題', (await names('textbox')).join() === '標題,變數,數值', `${await names('textbox')}`);
    done('heard', p);
  }

  async function shapes() {
    const files = { 'sheet.scene': await scene(SHEET), 'play.scene': await scene(PLAY) };
    await eachWindow('shapes', async (p, label, w, h) => {
      const wrong = [];
      let count = 0;
      const look = async (what) => { await p.step(3); count++; for (const t of [...await p.js(FITS), ...await p.js(SHOWS)]) wrong.push(`${what}: ${t}`); if (outDir && w === 844) await p.shot(`${outDir}/sheet_${label}${count}.png`); };
      const end = async (what) => { const low = await p.js(`(async () => { const l = [...document.querySelectorAll('.page.sheet .list')].find((l) => l.getClientRects().length); l.scrollTop = 1e7; ${frames}; ${frames}; return Math.min(l.getBoundingClientRect().bottom, innerHeight) - [...l.querySelectorAll('.row, .remove')].filter((e) => e.getClientRects().length).at(-1).getBoundingClientRect().bottom; })()`); if (low < -0.5) wrong.push(`${what}: its end is ${Math.round(-low)} px too low`); };
      const press1 = (id) => press(p, id), rows = async () => (await page(p)).list.rows;
      if ((await p.state()).ui.sheet_open) await press1('to_scene');
      await menu(p, '事件表'); await look('事件表'); await end('事件表');
      const blocks = await rows();
      await press1(`sheet_head ${blocks[1][0]}`); await look('an event'); await end('an event');
      await press1(`sheet_break ${blocks[1][0]}`); await look('an event with a breakpoint'); await press1(`sheet_break ${blocks[1][0]}`);
      const parts = await rows();
      await press1(`sheet_line ${parts[2][0]}`); await look('an open action');
      await press1(`sheet_text ${parts[2][0]} 1 x y`); await look('a refused text');
      await press1('add_condition'); await look('新增條件'); await end('新增條件'); await press1('to_event'); await press1('to_sheet');
      await press1(`sheet_head ${blocks[3][0]}`); const spawn = (await rows()).at(-1)[0]; await press1(`sheet_line ${spawn}`); await look('an action of six parts'); await press1('to_sheet');
      await press1(`sheet_head ${blocks[5][0]}`); await look('a machine'); await end('a machine');
      const { board } = await page(p), goes = await rows();
      await press1(`sheet_line ${board.states[1][0]}`); await look('a chosen state');
      await press1(`sheet_line ${goes[1][0]}`); await look('an open transition, a chosen state');
      await press1('add_transition'); await look('新增轉換'); await press1('to_machine');
      await press1('play'); await p.step(30); await look('a machine, playing'); await press1('to_sheet'); await look('事件表, playing'); await end('事件表, playing');
      await press1('stop'); await press1('to_scene');
      await menu(p, '對話'); await look('對話');
      const talks = await rows();
      await press1(`sheet_head ${talks[0][0]}`); await look('a section'); await end('a section');
      const said = await rows();
      await press1(`sheet_line ${said[0][0]}`); await look('an open said line');
      await press1(`sheet_line ${said[3][0]}`); await look('an open choice');
      await press1('add_choice'); await look('新增選項'); await press1('to_dialogue'); await press1('to_dialogues'); await press1('to_scene');
      check(`shapes: ${label}${w} x ${h}, the pages in ${count} states`, wrong.length === 0, [...new Set(wrong)].slice(0, 6).join('; '));
    }, { scene: 'sheet.scene', files });
  }
  return { sheets, long, fields, lines: fingers, live, board, heard, shapes };
}
