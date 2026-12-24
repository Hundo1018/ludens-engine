// The parts of editor_panel_check.mjs for the 資料表 pages (editor/web/table.mjs), each in its own Chrome:
//   tables     every step of tests/data/editor_tables_taps.txt, recorded when the module still drew these pages, changes the same
//   big        7,000 rows of 14 fields (MAX_TABLE_ROWS lines, editor/table_edit.mojo): at most 61 rows on the page, none missing in view, ms per frame, a search
//   typed      a value that is typed in: what ends it, an input method, a refusal, a phone's keyboard
//   follow     復原 and 重做, playing, fingers, a table that is closed
//   odd        an empty table, an enumeration with the words - and +, a long reason, the line under the heads
//   told_table what a screen reader is told
//   windows    every page in every window of the part `sizes`: the rules of the part `fits`, and the page shows what the module says
import { readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';
import { FITS } from './editor_panel_lists.mjs';

const KINDS = ['sword', 'bow', 'axe', 'spear', 'staff'];
/** `loot`: `rows` entries of four fields, the first three with a damage above the maximum; `fields` more integers. */
function loot(rows, fields = 0) {
  const more = Array.from({ length: fields }, (_, i) => `stat_${i}`);
  let t = `ludens-table 1 schema 1\n# ${rows} weapons\n`;
  for (let i = 0; i < rows; i++) {
    const p = `loot.w${String(i).padStart(3, '0')}.`;
    t += `${p}name = "${i % 7 === 0 ? '劍 ' : 'item '}${i}"\n${p}kind = ${KINDS[i % 5]}\n${p}damage = ${i < 3 ? 250 : (i * 37) % 101}\n${p}weight = ${(i % 10) + 1}\n${more.map((f, j) => `${p}${f} = ${(i * 7 + j) % 1000}\n`).join('')}`;
  }
  const s = `ludens-schema 1
loot.schema.version = 1
loot.schema.name.kind = string
loot.schema.name.default = ""
loot.schema.kind.kind = enumeration
loot.schema.kind.values = ${KINDS.join(' ')}
loot.schema.kind.default = sword
loot.schema.damage.kind = integer
loot.schema.damage.required = true
loot.schema.damage.min = 0
loot.schema.damage.max = 100
loot.schema.weight.kind = integer
loot.schema.weight.min = 0
loot.schema.weight.default = 1
${more.map((f) => `loot.schema.${f}.kind = integer\n`).join('')}`;
  return { 'loot.table': t, 'loot.schema': s };
}

// Where the page shows something else than the module says: a list of messages
const SHOWS = `(() => {
  const { table } = JSON.parse(game.pagePanel()).panel.page, root = document.querySelector('.page.table'), out = [];
  const seen = (e) => e.getClientRects().length > 0, all = (q) => [...root.querySelectorAll(q)].filter(seen), texts = (q) => all(q).map((e) => e.textContent);
  const same = (what, is, want) => { if (JSON.stringify(is) !== JSON.stringify(want)) out.push(what + ': ' + JSON.stringify(is) + ', not ' + JSON.stringify(want)); };
  same('the title', [texts('h2')[0], root.querySelector('.title small').textContent], [table.title, table.note]);
  if (table.view === 'list') same('the tables', all('.row > button').map((b) => [...b.querySelectorAll('span, small')].map((e) => e.textContent)), [...table.tables.map(([name, says]) => [name, says]), ...(table.lacks ? [[table.lacks.replace('.schema', ''), '缺 ' + table.lacks]] : [])]);
  if (table.view === 'grid') {
    if (document.activeElement !== root.querySelector('.search input')) same('the search', root.querySelector('.search input').value, table.query);
    same('the heads', texts('.heads > button').map((t) => t.replaceAll('\\u200b', '')), table.fields.map(([name, , way]) => name + ['', ' ▲', ' ▼'][way]));
    const rows = new Map(all('.row').map((r) => [r.firstChild.textContent, [...r.children].slice(1).map((c) => [c.textContent, c.classList.contains('wrong') ? 1 : c.classList.contains('edited') ? 2 : 0])]));
    same('how many rows', rows.size, table.list.rows.length);
    for (const [id, , ...cells] of table.list.rows) same('row ' + id, rows.get(id), cells);
    const mid = (e) => { const r = e.getBoundingClientRect(); return [Math.round(r.left), Math.round(r.right)]; };
    if (table.list.count) same('the columns', all('.heads > button').map(mid), [...all('.row')[0].children].slice(1).map(mid));
  }
  if (table.view === 'cell') {
    const { cell } = table, input = root.querySelector('.edit input');
    if (document.activeElement !== input) same('the value', input.value, cell.text);
    same('the choices', all('.grid button').map((b) => [b.textContent, +(b.getAttribute('aria-pressed') === 'true')]), cell.values.map(([label, on]) => [label, +on]));
    same('the buttons', texts('.one .act'), [cell.fix, ...(cell.share === null ? [] : ['顯示 %']), ...(cell.sim ? ['模擬掉落'] : [])].filter(Boolean));
    same('what is wrong', all('.error').map((e) => e.textContent).join(), cell.error);
    same('− and ＋', all('.edit .sq').length, cell.steps ? 2 : 0);
  }
  return out;
})()`;

/** `check`, `done`, `cost`, `button`, `eachWindow` are editor_panel_check.mjs's own. */
export function tableParts({ base, root, outDir, check, done, cost, button, eachWindow }) {
  const read = (n) => readFileSync(new URL(`tests/data/${n}`, root), 'utf8');
  const wide = (text) => text.replaceAll('loot', 'wide').replaceAll('stat_', 'critical_hit_chance_').replaceAll('item ', 'a halberd with a name of forty letters '); // names that do not fit
  const FILES = { ...loot(600), ...Object.fromEntries(Object.entries(loot(40, 10)).map(([name, text]) => [wide(name), wide(text)])), ...Object.fromEntries(['weapons', 'ammo', 'moods'].flatMap((n) => [`${n}.table`, `${n}.schema`]).map((n) => [n, read(n)])) };
  // The browser's file dialogs: `__open` answers the next one, `__saved` says what was written
  const PICKERS = `(() => { window.__saved = [];
    window.showOpenFilePicker = async () => { if (!window.__open) throw new DOMException('no', 'AbortError'); const [name, text] = window.__open, f = new File([text], name); return [{ name, getFile: async () => f }]; };
    window.showSaveFilePicker = async ({ suggestedName }) => ({ name: suggestedName, createWritable: async () => { const parts = []; return { write: async (b) => { parts.push(b); }, close: async () => {
      const all = new Uint8Array(await new Blob(parts).arrayBuffer()); let h = 2166136261; for (const c of all) h = Math.imul(h ^ c, 16777619) >>> 0; window.__saved.push(suggestedName + ' ' + all.length + ' bytes ' + h.toString(16)); } }; } }); })()`;
  const open = async ({ query = '', ...more } = {}) => {
    const p = await openPage({ chrome: process.argv[2], url: `${base}/index.html?offscreen&manual&nomusic&scenefile=hall.scene${query}`, density: 2, draw: false, ...more });
    await p.js(PICKERS);
    for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
    await p.step(5); // the page's buttons come with the first frames
    return { ...p, tapAt: p.tap };
  };
  const lines = (s) => s.journal.filter((l) => !/^tick /.test(l));
  /** What `q`, an expression of `all(selector)`, finds: brought into view, and its middle. */
  const find = (p, q) => p.js(`(() => {
    const all = (q) => [...document.querySelectorAll('.page.table ' + q)].filter((e) => e.getClientRects().length), e = ${q};
    if (!e || e.disabled && !e.matches('input')) return false;
    e.scrollIntoView({ block: 'nearest' });
    const r = e.getBoundingClientRect();
    return [r.x + r.width / 2, r.y + r.height / 2];
  })()`);
  const tap = async (p, q) => { const at = await find(p, q); if (at) await p.tapAt(...at); await p.step(3); return at; };
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const menu = async (p, name) => { await press(p, 'more'); const m = (await p.state()).ui.menu.find((m) => m[0] === name)[1]; await p.tapAt((m[0] + m[2] / 2) / p.density, (m[1] + m[3] / 2) / p.density); await p.step(3); };
  const key = async (p, name, code, vk, more = {}) => { for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, key: name, code, windowsVirtualKeyCode: vk, ...(type === 'keyDown' ? more : {}) }); await p.step(1); } };
  const write = async (p, text) => { await key(p, 'a', 'KeyA', 65, { modifiers: 2, commands: ['selectAll'] }); await key(p, 'Backspace', 'Backspace', 8); if (text) { await p.send('Input.insertText', { text }); await p.step(3); } };
  const FILE = `all('.bar .act')[0]`;
  /** Answers the file dialog behind `FILE` with `name`; no name: it is cancelled. */
  const pick = async (p, name, files = FILES) => {
    await p.js(`window.__open = ${JSON.stringify(files[name] ? [name, files[name]] : null)}`);
    const at = await tap(p, FILE);
    for (let i = 0; i < 40; i++) { await p.step(); await p.sleep(20); if ((await p.state()).ui.table_pick === -1) break; }
    return at;
  };
  const load = async (p, name, files = FILES) => { if (!(await p.state()).ui.table_open) await menu(p, '資料表'); await pick(p, `${name}.table`, files); await pick(p, `${name}.schema`, files); await p.step(3); };
  const page = (p) => p.js(`JSON.parse(game.pagePanel()).panel.page.table`);
  const frames = `await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))`;

  const KEYS = ['panel', 'tab', 'check_open', 'table_open', 'table_mode', 'tables', 'table_listed', 'table_bad', 'table_entry', 'pop'];
  async function tables() {
    const values = (s) => ({ playing: s.playing, undo: s.can_undo, redo: s.can_redo, sel: s.selection.join(' '), ...Object.fromEntries(KEYS.map((k) => [k, s.ui[k]])) });
    const changes = (a, b) => {
      const was = values(a), is = values(b), out = Object.keys(is).filter((k) => was[k] !== is[k]).map((k) => `${k} ${is[k]}`);
      out.push(...lines(b).slice(lines(a).length).map((l) => `"${l}"`));
      if (JSON.stringify(a.ui.clicks) !== JSON.stringify(b.ui.clicks)) out.push(`(${b.ui.clicks.at(-1)})`);
      if (a.refused !== b.refused) out.push(`REFUSED ${b.messages.at(-1)}`);
      return out.join(', ');
    };
    const flows = [];
    for (const row of read('editor_tables_taps.txt').split('\n')) {
      if (!row || row[0] === '#') continue;
      if (row.startsWith('open ')) flows.push([]); else flows.at(-1).push(row);
    }
    await Promise.all(flows.map(async (steps, flow) => {
      const p = await open();
      let was = await p.state(), bad = 0;
      for (const [i, row] of steps.entries()) {
        const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' '), n = Number(rest[0]);
        let found = true;
        if (verb === 'frames') await p.step(n);
        else if (verb === 'menu') { const [, m] = was.ui.menu.find((m) => m[0] === what); await p.tapAt((m[0] + m[2] / 2) / p.density, (m[1] + m[3] / 2) / p.density); }
        else if (verb === 'top' || verb === 'tools') await p.tapAt(...await p.js(`(() => { const r = ${button(verb, what)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`));
        else if (verb === 'pick') found = await pick(p, what);
        else {
          found = await tap(p, { table: `all('.rows .row > button')[${n}]`, close: `all('.bar .act')[1]`, search: `all('.search input')[0]`, sort: `all('.heads > button')[${n}]`, columns: `all('.more')[${what === '>' ? 1 : 0}]`, bad: `all('.more')[2]`, export: `all('.more')[3]`,
            cell: `all('.row').find((r) => r.getAttribute('aria-posinset') === '${n + 1}')?.children[${1 + Number(rest[1])}]`, text: `all('.edit input')[0]`, 'text-leave': `all('.edit input')[0]`, reset: `all('.bar .act')[0]`, done: `all('.bar .act')[1]`,
            value: { '-': `all('.edit .sq')[0]`, '+': `all('.edit .sq')[1]` }[what] ?? `all('.grid button, .one .act').find((b) => b.textContent === ${JSON.stringify(what)})` }[verb]);
          if (verb === 'search' || verb.startsWith('text')) await write(p, what);
          if (verb === 'text') await key(p, 'Enter', 'Enter', 13);
          if (verb === 'export') await p.sleep(200);
        }
        await p.step(3);
        const is = await p.state(), saved = await p.js('window.__saved.splice(0).join()'), got = changes(was, is) + (saved ? `, saved ${saved}` : '');
        was = is;
        // a button that is off is not there to be tapped: right where the step changes nothing
        if (got !== want || (!found && want)) { check(`tables: step ${i + 1} of flow ${flow + 1} \`${step}\``, false, `${found ? got : 'no such button'}, not ${want}`); if (++bad > 3) break; }
        if (verb !== 'text-leave' && is.ui.table_open && is.ui.panel) for (const t of await p.js(SHOWS)) { check(`tables: after step ${i + 1} of flow ${flow + 1} \`${step}\``, false, t); if (++bad > 3) break; }
      }
      check(`tables: ${steps.length} steps change what they changed when the module drew the pages`, bad === 0, was.hash);
      done('tables', p);
    }));
  }

  /** The pages in the states that the pictures of the drawn ones were taken in. */
  const TOUR = [['empty'], ['half', 'pick loot.table'], ['grid', 'pick loot.schema'], ['bad', 'damage', 'bad'], ['int', 'cell w000 damage'], ['enum', 'done', 'bad', 'cell w002 kind'],
    ['wide', 'done', 'back', 'load wide', 'more', 'more'], ['long', 'cell w003 critical_hit_chance_9'], ['bool', 'done', 'back', 'load weapons', 'cell bow two_handed', 'value bow two_handed true'], ['edited', 'done'], ['list', 'back']];
  async function tour(p, look) {
    await menu(p, '資料表');
    for (const [name, ...steps] of TOUR) {
      for (const step of steps) {
        const [verb, ...rest] = step.split(' '), what = rest.join(' ');
        if (verb === 'pick') await pick(p, what);
        else if (verb === 'load') await load(p, what);
        else if (verb === 'back') await press(p, 'to_tables');
        else if (verb === 'damage') await press(p, 'table_sort damage');
        else await press(p, `table_${step}`);
      }
      await look(name);
    }
  }
  async function big() {
    const text = loot(7000, 10), p = await open({ phone: true });
    await load(p, 'loot', text);
    const up = await cost(p, 'game.step(1, false);', 0.5);
    check('big: 7,000 rows of 14 fields: at most 0.5 ms per frame', up <= 0.5, up.toFixed(3));
    const LIST = `[...document.querySelectorAll('.page.table .list')].find((l) => l.getClientRects().length)`;
    const GAPS = `(() => { const l = ${LIST}, r = l.getBoundingClientRect(), a = l.querySelector('.all').getBoundingClientRect(), out = []; for (let y = Math.max(r.top, a.top) + 3; y < Math.min(r.bottom, innerHeight, a.bottom) - 3; y += 9) if (!document.elementFromPoint(r.left + r.width / 2, y)?.closest('.row')) out.push(y); return out; })()`;
    const info = await p.js(`(async () => { const l = ${LIST}; let most = 0, gaps = 0; for (let i = 0; i <= 40; i++) { l.scrollTop = (l.scrollHeight - l.clientHeight) * ((i * 17) % 41) / 40; ${frames}; game.step(1, false); ${frames}; most = Math.max(most, l.querySelectorAll('.row').length); gaps += ${GAPS}.length; } l.scrollTop = 0; return [most, gaps]; })()`);
    check('big: at most 61 rows on the page, none missing in 41 places', info[0] <= 61 && info[1] === 0, `${info}`);
    // the id column and the heads stay over their columns at the end of the list
    await p.js(`${LIST}.scrollTop = 1e9`);
    await p.sleep(100); await p.step(4);
    const wrong = await p.js(SHOWS);
    check('big: the end of the list shows what the module says', wrong.length === 0 && (await page(p)).list.rows.at(-1)[0] === 'w6999', wrong.slice(0, 3).join('; '));
    await tap(p, `all('.search input')[0]`);
    await write(p, 'w69');
    const found = await page(p), at = await p.js(`${LIST}.scrollTop`);
    check('big: a search starts at the top', at === 0 && found.list.count > 0 && found.list.rows[0][0].includes('w69'), `${at}, ${found.list.count} rows, ${found.list.rows[0]?.[0]}`);
    done('big', p);
  }

  async function typed() {
    const p = await open({ phone: true }), INPUT = `all('.edit input')[0]`;
    await load(p, 'loot');
    await press(p, 'table_cell w005 name');
    const before = lines(await p.state()).length, since = async () => lines(await p.state()).slice(before);
    const field = () => p.js(`(() => { const e = document.activeElement; return e.tagName === 'INPUT' ? e.value : ''; })()`);
    await tap(p, INPUT);
    check('typed: one tap and the value is typed in', (await field()) === '"item 5"', await field());
    await write(p, '"斧"');
    await key(p, 'Escape', 'Escape', 27);
    check('typed: Esc takes it back', (await since()).length === 0 && (await p.js(`document.querySelector('.page.table .edit input').value`)) === '"item 5"', `${await since()}`);
    await tap(p, INPUT);
    await key(p, 'Enter', 'Enter', 13);
    check('typed: a value that is as it was is not sent', (await since()).length === 0 && (await p.state()).refused === 0, `${await since()}`);
    await tap(p, INPUT);
    await write(p, '"斧頭"');
    for (const text of ['ㄑ', 'ㄑㄧ']) await p.send('Input.imeSetComposition', { text, selectionStart: text.length, selectionEnd: text.length });
    await tap(p, `all('.bar .act')[1]`); // 完成
    check('typed: 完成 takes what was typed, without unfinished bopomofo', `${await since()}` === 'table_set loot w005 name "斧頭"' && (await page(p)).view === 'grid', `${await since()}`);
    // refused: the reason is under the title and the old value is back
    await press(p, 'table_cell w005 damage');
    await tap(p, INPUT);
    await write(p, '900');
    await key(p, 'Enter', 'Enter', 13);
    const said = await p.js(`[document.querySelector('.page.table .title small').textContent, document.querySelector('.page.table .edit input').value]`);
    check('typed: a refused value: why, and the old one is back', /100/.test(said[0]) && said[1] === String((5 * 37) % 101), `${said}`);
    await tap(p, INPUT);
    const where = await p.js(`(() => { const r = document.activeElement.getBoundingClientRect(); return [Math.round(r.bottom), innerHeight]; })()`);
    check("typed: the field is above a phone's keyboard, which covers 60 % of the window", where[0] <= 0.4 * where[1] + 1, `${where}`);
    await key(p, 'Escape', 'Escape', 27);
    done('typed', p);
  }

  async function follow() {
    const p = await open({ phone: true });
    await load(p, 'loot', loot(600, 10));
    await press(p, 'table_cell w005 damage');
    const text = async () => { await p.step(3); const w = await p.js(SHOWS); return `${(await page(p)).cell?.text}${w.length ? ` BUT ${w[0]}` : ''}`; }, seen = [];
    for (const what of ['table_value w005 damage +', 'undo', 'redo', 'table_reset w005 damage']) { await press(p, what); seen.push(await text()); }
    check('follow: 復原, 重做 and 重設 show in the open cell', seen.join() === '85,84,85,84', seen.join());
    // off while playing, and looks it; the grid still works
    await press(p, 'play'); await p.step(3);
    const off = await p.js(`[...document.querySelectorAll('.page.table :is(.edit button, .edit input, .bar .act:first-child)')].filter((e) => e.getClientRects().length).map((e) => e.disabled).join()`);
    const n = lines(await p.state()).length;
    for (const what of ['table_value w005 damage +', 'table_text w005 damage 3', 'table_done', 'table_sort weight', 'table_cell w009 kind', 'table_value w009 kind sword', 'table_done']) await press(p, what);
    check('follow: while playing no value can be changed, and sorting works', off === 'true,true,true,true' && lines(await p.state()).length === n && (await page(p)).fields.some(([f, , way]) => f === 'weight' && way), `${off}; ${lines(await p.state()).slice(n)}`);
    await press(p, 'stop');
    // a finger that is down on a row of a page that goes away, and one that scrolls
    const at = await find(p, `all('.row')[1].children[1]`);
    await p.touch('touchStart', [at]);
    await press(p, 'table_cell w009 kind');
    await press(p, 'table_done');
    await p.touch('touchEnd', []); await p.step(3);
    const one = (await page(p)).view;
    await p.touch('touchStart', [at]);
    for (let i = 1; i <= 6; i++) { await p.touch('touchMove', [[at[0], at[1] + (at[1] > 200 ? -20 : 20) * i]]); await p.sleep(12); }
    await p.touch('touchEnd', []); await p.step(5);
    check('follow: neither a finger whose page went away nor one that scrolls opens a cell', one === 'grid' && (await page(p)).view === 'grid', `${one} ${(await page(p)).view}`);
    // while a finger rests on a cell, then on a head, another one steps the columns: the first presses nothing when it lifts
    const rested = [];
    for (const q of [`all('.row')[1].children[1]`, `all('.heads > button')[1]`]) {
      const a = await find(p, q), b = await find(p, `all('.more')[1]`), was = (await page(p)).fields;
      await p.touch('touchStart', [[...a, 1]]);
      await p.touch('touchStart', [[...a, 1], [...b, 2]]);
      await p.touch('touchEnd', [[...b, 2]]); await p.step(4);
      const now = (await page(p)).fields;
      await p.touch('touchEnd', []); await p.step(4);
      const end = await page(p);
      rested.push(now[0][0] !== was[0][0] && end.view === 'grid' && `${end.fields}` === `${now}`);
      if (end.view === 'cell') await press(p, 'table_done');
      await press(p, 'table_less');
    }
    check('follow: a finger on a cell or a head whose column changed under it opens and sorts nothing', rested.join() === 'true,true', rested.join());
    // the table goes away under its cell
    await press(p, 'table_cell w009 kind');
    await p.line('table_close loot'); await p.step(5);
    check('follow: a table that is closed takes its cell with it', (await page(p)).view === 'list' && !(await p.js(SHOWS)).length, JSON.stringify(await page(p)).slice(0, 200));
    await press(p, 'undo');
    check('follow: and 復原 lists it again', (await page(p)).tables.map(([name]) => name).join() === 'loot', JSON.stringify((await page(p)).tables));
    done('follow', p);
  }

  async function odd() {
    const p = await open({ phone: true, query: '&textscale=2' }), names = ['-', '+', '空白', 'zero', 'a_word_of_more_than_thirty_letters', 'another_word_of_more_than_thirty_letters'];
    const schema = (n) => `ludens-schema 1\n${n}.schema.version = 1\n${n}.schema.sign.kind = enumeration\n${n}.schema.sign.values = ${names.join(' ')}\n${n}.schema.sign.optional = true\n${n}.schema.count.kind = integer\n`;
    const files = { 'odd.table': 'ludens-table 1 schema 1\nodd.a.sign = zero\nodd.a.count = 1\nodd.b.sign = nothing_of_these\nodd.b.count = 2\n', 'odd.schema': schema('odd'), 'none.table': 'ludens-table 1 schema 1\n', 'none.schema': schema('none') };
    await load(p, 'odd', files);
    const line = await p.js(`[...document.querySelectorAll('.page.table .heads > button')].every((b) => getComputedStyle(b).backgroundColor === 'rgba(0, 0, 0, 0)')`);
    check('odd: nothing covers the line under the heads', line);
    await press(p, 'table_cell a sign');
    const sent = [], from = lines(await p.state()).length, offers = await p.js(`[...document.querySelectorAll('.page.table .grid button')].map((b) => b.textContent)`);
    for (const [i] of names.entries()) { await tap(p, `all('.grid button')[${i}]`); sent.push(lines(await p.state()).at(-1).split(' ').at(-1)); }
    await tap(p, `all('.grid button')[${names.length}]`); sent.push(lines(await p.state()).at(-1).split(' ').at(-1));
    check('odd: every word of an enumeration can be chosen, - and + and 空白 too, and none', sent.join() === [...names, 'none'].join() && new Set(offers).size === names.length + 1, `${sent}; ${offers}; from ${from}`);
    await press(p, 'table_done');
    await press(p, 'table_cell b sign');
    const [tall, over] = await p.js(`(() => { const e = document.querySelector('.page.table .error'), one = e.parentElement; return [e.getClientRects()[0].height / parseFloat(getComputedStyle(e).lineHeight), one.scrollWidth - one.clientWidth]; })()`);
    const fits = (await p.js(FITS)).filter((t) => /wider/.test(t)); // the reason is a sentence and the long words are cut
    check('odd: a long reason takes one line, at 200 % text too', tall < 1.5 && over <= 0 && !fits.length, `${tall.toFixed(1)} lines, ${over} px over; ${fits}`);
    await press(p, 'table_done');
    await press(p, 'to_tables');
    await load(p, 'none', files);
    const empty = async () => p.js(`[...document.querySelectorAll('.page.table .empty')].filter((e) => e.getClientRects().length).map((e) => e.textContent).join()`);
    const plain = await empty();
    await tap(p, `all('.search input')[0]`); await write(p, 'x');
    check('odd: 沒有結果 only after a search', plain === '' && (await empty()) === '沒有結果', `"${plain}", "${await empty()}"`);
    done('odd', p);
  }

  async function read_out() {
    const p = await open();
    await load(p, 'loot');
    const names = async (role) => (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored && n.role?.value === role).map((n) => n.name?.value ?? '');
    const grid = await names('button');
    check('heard: a cell by its row, its field and its value', grid.includes('w000 damage 250，有問題') && grid.includes('w003 kind spear') && grid.includes('問題 3') && grid.includes('damage'), grid.slice(0, 20).join(' | '));
    check('heard: the page and its title', (await names('tabpanel')).includes('資料表') && (await names('heading')).includes('loot') && (await names('textbox')).join() === '搜尋', `${await names('heading')}`);
    await press(p, 'table_cell w000 damage');
    const cell = await names('button');
    check('heard: one cell', ['減少', '增加', '改成 100', '重設', '完成'].every((n) => cell.includes(n)) && (await names('textbox')).join() === 'damage', cell.join(' | '));
    done('heard', p);
  }

  async function windows() {
    await eachWindow('windows', async (p, label, w, h) => {
      const wrong = [];
      await p.js(PICKERS);
      if ((await p.state()).ui.table_open) await press(p, 'close');
      await tour({ ...p, tapAt: p.tapAt ?? p.tap }, async (name) => {
        await p.step(3);
        for (const t of [...await p.js(FITS), ...await p.js(SHOWS)]) wrong.push(`${name}: ${t}`);
        if (outDir && w === 844) await p.shot(`${outDir}/table_${label}${w}x${h}_${name}.png`);
      });
      for (const t of ['weapons', 'wide', 'loot']) { await press(p, `table_pick ${t}`); await press(p, 'to_tables'); await press(p, `table_close ${t}`); }
      await press(p, 'to_scene');
      check(`windows: ${label}${w} x ${h}, the pages in ${TOUR.length} states`, wrong.length === 0, [...new Set(wrong)].slice(0, 6).join('; '));
    });
  }
  return { tables, big, typed, follow, odd, told_table: read_out, windows };
}
