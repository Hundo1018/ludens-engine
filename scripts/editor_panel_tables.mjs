// The parts of editor_panel_check.mjs for the 資料表 pages (editor/web/table.mjs), each in its own Chrome:
//   tables     every step of tests/data/editor_tables_taps.txt, recorded when the module still drew these pages, changes the same
//   big        7,000 rows of 14 fields (MAX_TABLE_ROWS lines, editor/table_edit.mojo): at most 61 rows on the page, none missing in view, ms per frame, a search
//   typed      a value that is typed in: what ends it, an input method, a refusal, a phone's keyboard
//   follow     復原 and 重做, playing, fingers, a table that is closed
//   odd        an empty table, an enumeration with the words - and +, a long reason, the line under the heads
//   drops      模擬掉落: a run of 100,000 drops, ms per frame while a simulation runs, what stops one, fingers
//   told_table what a screen reader is told
//   table_rows 加一列, 複製 and 刪除 in a table of 600 rows and in an empty one: refused ids, fast fingers, 復原, playing
//   slide      the sliders of a cell: a finger, two fingers, the keys, 復原 under a finger, a scroll, playing, a report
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
  same('the title', [texts('h2')[0], root.querySelector('.title > small').textContent], [table.title, table.note]);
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
    if (document.activeElement !== input && !input.ariaInvalid) same('the value', input.value, cell.text);
    same('the choices', all('.grid button').map((b) => [b.textContent, +(b.getAttribute('aria-pressed') === 'true')]), cell.values.map(([label, on]) => [label, +on]));
    same('the buttons', texts('.one .act'), [cell.fix, ...(cell.share === null ? [] : ['顯示 %']), ...(cell.sim ? ['模擬掉落'] : [])].filter(Boolean));
    same('what is wrong', all('.error').map((e) => e.textContent).join(), cell.error);
    same('− and ＋', all('.edit .sq').length, cell.steps ? 2 : 0);
    same('the sliders', all('.slide .track').map((e) => [e.ariaValueNow, e.ariaValueMin, e.ariaValueMax]), cell.slides.map(([, text]) => [text, ...cell.range]));
    all('.slide').forEach((e, i) => {
      const t = e.querySelector('.track').getBoundingClientRect(), k = e.querySelector('.knob').getBoundingClientRect(), off = k.left + k.width / 2 - t.left - cell.slides[i][0] * t.width;
      if (Math.abs(off) > 0.6) out.push('the knob of slider ' + i + ' is ' + off.toFixed(1) + ' px off');
    });
  }
  if (table.view === 'row') {
    const { entry, next } = table.row, input = root.querySelector('.edit small + input');
    if (document.activeElement !== input && !input.ariaInvalid) same('the id', input.value, next);
    same('the buttons', texts('.one .act, .bar .act').filter((t) => ['複製', '加一列', '刪除'].includes(t)), entry ? ['複製', '刪除'] : ['加一列']);
  }
  if (table.view === 'sim') {
    const { sim } = table, { got } = sim, one = (q) => all(q)[0];
    same('the chance', texts('.says'), [sim.says]);
    same('the counts', all('.track button').map((b) => [parseInt(b.textContent) * (b.textContent.includes('萬') ? 1e4 : 1), b.getAttribute('aria-pressed') === 'true']), [1000, 10000, 100000].map((n) => [n, n === sim.runs]));
    same('執行', !one('.runs .act').disabled, sim.can);
    same('how far', texts('.busy'), sim.busy ? ['模擬中 ' + sim.busy.join(' / ')] : []);
    same('the results', [...texts('.worst b'), ...texts('.sim dd'), ...texts('.never')], got ? [got.p99, got.p50, got.p90, got.mean, ...(got.capped ? ['未掉落 ' + got.capped] : [])] : []);
    if (got) {
      const room = one('.bars').getBoundingClientRect(), most = Math.max(...got.bars);
      if (room.height < 60) out.push('the picture is ' + room.height + ' px high');
      same('the bars', all('.bars i').map((e) => Math.abs(e.getBoundingClientRect().height - room.height * got.bars[[...e.parentNode.children].indexOf(e)] / most) < 0.6).filter((ok) => !ok).length, 0);
      same('the end of the axis', texts('.axis span'), ['0', String(got.span)]);
    }
  }
  if (table.view === 'seq') {
    const rows = new Map(all('.row').map((r) => [r.getAttribute('aria-posinset'), [...r.querySelectorAll('span')].map((e) => [e.textContent, +e.classList.contains('got')])]));
    same('how many rows', rows.size, table.drops.rows.length);
    for (const [first, ...drops] of table.drops.rows) same('the row of ' + first, rows.get(String((first + 3) / 4)), Array.from({ length: 4 }, (_, i) => (drops[i] ? [first + i + drops[i][0], drops[i][1]] : ['', 0])));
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
  const menu = async (p, name) => { await press(p, 'more'); await p.tapAt(...await p.item(name)); await p.step(3); };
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
  const LIST = `[...document.querySelectorAll('.page.table .list')].find((l) => l.getClientRects().length)`;
  const frames = `await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))`;

  const KEYS = ['panel', 'tab', 'check_open', 'table_open', 'table_mode', 'tables', 'table_listed', 'table_bad', 'table_entry', 'table_sim_p99', 'table_sim_worst', 'table_seq_fnv', 'pop'];
  /** Frames until the simulation is done. */
  const finish = async (p) => { for (let i = 0; i < 4000 && (await page(p)).sim?.busy; i += 5) await p.step(5); };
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
      if (row.startsWith('open ')) flows.push([row.slice(5)]); else flows.at(-1).push(row);
    }
    await Promise.all(flows.map(async ([name, ...steps], flow) => {
      const p = await open();
      let was = await p.state(), bad = 0;
      for (const [i, row] of steps.entries()) {
        const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' '), n = Number(rest[0]);
        let found = true;
        if (verb === 'frames') await p.step(n);
        else if (verb === 'menu') await p.tapAt(...await p.item(what));
        else if (verb === 'top' || verb === 'tools') await p.tapAt(...await p.js(`(() => { const r = ${button(verb, what)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`));
        else if (verb === 'pick') found = await pick(p, what, name === 'stats' ? loot(600, 2) : FILES);
        else if (verb === 'wait') await finish(p);
        else {
          found = await tap(p, { table: `all('.rows .row > button')[${n}]`, close: `all('.bar .act')[1]`, search: `all('.search input')[0]`, sort: `all('.heads > button')[${n}]`, columns: `all('.more')[${what === '>' ? 1 : 0}]`, bad: `all('.more')[2]`, export: `all('.more')[3]`,
            cell: `all('.row').find((r) => r.getAttribute('aria-posinset') === '${n + 1}')?.children[${1 + Number(rest[1])}]`, text: `all('.edit input')[0]`, 'text-leave': `all('.edit input')[0]`, reset: `all('.bar .act')[0]`, done: `all('.bar .act')[1]`,
            runs: `all('.sim .track button')[${n}]`, run: `all('.sim .act')[0]`, worst: `all('.sim .worst')[0]`,
            value: { '-': `all('.edit .sq')[0]`, '+': `all('.edit .sq')[1]` }[what] ?? `all('.grid button, .one .act').find((b) => b.textContent === ${JSON.stringify(what)})` }[verb]);
          if (verb === 'search' || verb.startsWith('text')) await write(p, what);
          if (verb === 'text') await key(p, 'Enter', 'Enter', 13);
          if (verb === 'export') await p.sleep(200);
        }
        await p.step(3);
        const is = await p.state(), saved = await p.js('window.__saved.splice(0).join()'), got = changes(was, is) + (saved ? `, saved ${saved}` : '');
        const held = verb === 'text' && got.includes('REFUSED') ? await p.js(`document.querySelector('.table .edit input[aria-invalid]')?.value`) : what;
        if (held !== what) { bad++; check(`tables: step ${i + 1} of flow ${flow + 1} \`${step}\` keeps what was refused`, false, `${held}`); }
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
    ['wide', 'done', 'back', 'load wide', 'more', 'more'], ['long', 'cell w003 critical_hit_chance_9'], ['bool', 'done', 'back', 'load weapons', 'cell bow two_handed', 'value bow two_handed true'], ['edited', 'done'],
    ['vector', 'cell bow tint'], ['row', 'done', 'row bow'], ['new', 'back', 'row '],
    ['sim_off', 'back', 'back', 'open loot', 'cell w000 damage', 'sim w000 damage'], ['sim', 'back', 'done', 'cell w002 weight', 'sim w002 weight'], ['sim_done', 'runs 1000', 'run', 'finish'], ['drops', 'worst'], ['drops_end', 'end'], ['list', 'back', 'back', 'done', 'back']];
  async function tour(p, look) {
    await menu(p, '資料表');
    for (const [name, ...steps] of TOUR) {
      for (const step of steps) {
        const [verb, ...rest] = step.split(' '), what = rest.join(' ');
        if (verb === 'pick') await pick(p, what);
        else if (verb === 'load') await load(p, what);
        else if (verb === 'open') await press(p, `table_pick ${what}`);
        else if (verb === 'back') await press(p, { row: 'to_table', grid: 'to_tables', sim: 'to_cell', seq: 'to_sim' }[(await page(p)).view]);
        else if (verb === 'finish') await finish(p);
        else if (verb === 'end') { await p.js(`${LIST}.scrollTop = 1e9`); await p.sleep(100); await p.step(4); }
        else if (verb === 'damage') await press(p, 'table_sort damage');
        else await press(p, `table_${step}`);
      }
      const { view } = await page(p), want = name.startsWith('sim') ? 'sim' : name.startsWith('drops') ? 'seq' : view;
      if (view !== want) check(`tour: ${name} is up`, false, view);
      await look(name);
    }
  }
  async function big() {
    const text = loot(7000, 10), p = await open({ phone: true });
    await load(p, 'loot', text);
    const up = await cost(p, 'game.step(1, false);', 0.5);
    check('big: 7,000 rows of 14 fields: at most 0.5 ms per frame', up <= 0.5, up.toFixed(3));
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
    // refused: the reason is under the title and what was typed stays, marked; Escape brings the old value back
    await press(p, 'table_cell w005 damage');
    await tap(p, INPUT);
    await write(p, '900');
    await key(p, 'Enter', 'Enter', 13);
    const said = await p.js(`[document.querySelector('.page.table .title small').textContent, document.querySelector('.page.table .edit input').value]`);
    await tap(p, INPUT);
    await key(p, 'Escape', 'Escape', 27);
    said.push(await p.js(`document.querySelector('.page.table .edit input').value`));
    check('typed: a refused value: why, it stays, and Escape brings the old one back', /100/.test(said[0]) && said[1] === '900' && said[2] === String((5 * 37) % 101), `${said}`);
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
    // while playing a cell can be set, no row comes or goes; 停止 puts it back, 保留 brings it again
    await press(p, 'play'); await p.step(3);
    const off = await p.js(`[...document.querySelectorAll('.page.table :is(.edit button, .edit input, .bar .act:first-child)')].filter((e) => e.getClientRects().length).map((e) => e.disabled).join()`);
    await press(p, 'table_value w005 damage +'); const live = [await text()];
    await press(p, 'table_text w005 damage 3'); live.push(await text());
    const n = lines(await p.state()).length;
    for (const what of ['table_done', 'table_sort weight']) await press(p, what);
    check('follow: while playing a value can be changed, and sorting works', off === 'false,false,false,true' && live.join() === '85,3' && lines(await p.state()).length === n && (await page(p)).fields.some(([f, , way]) => f === 'weight' && way), `${off}; ${lines(await p.state()).slice(n)}`);
    await p.step(4); await press(p, 'stop'); await p.step(4); // over the grid, which leaves no scene to put the menu in
    const offers = await p.js(`[...document.querySelectorAll('button')].filter((e) => e.getClientRects().length && /^保留/.test(e.textContent.trim())).map((e) => e.textContent.trim()).join()`);
    await press(p, 'menu_keep'); await press(p, 'table_cell w005 damage'); const keeps = await text();
    await press(p, 'undo'); const undone = await text(); await press(p, 'table_done');
    check('follow: 停止 offers the changed cell, 保留 sets it, 復原 takes it back', offers === '保留 1 個改動' && keeps === '3' && undone === '84', `${offers}; ${keeps}; ${undone}`);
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

  /** ms per frame for the page while what it shows changes with every frame: 60 real answers of the module in turn. */
  const busy = async (p) => {
    await p.js(`(() => { const real = game.pagePanel, said = []; for (let i = 0; i < 60; i++) { game.step(1, false); said.push(real()); } window.runs = 0; window.__real = real; game.pagePanel = () => { real(); return said[runs++ % 60]; }; })()`);
    const ms = await cost(p, `window.shell.panel.poll(); document.querySelector('.panel').getBoundingClientRect();`, 0.5);
    await p.js('game.pagePanel = window.__real; 0');
    return ms;
  };
  async function drops() {
    const p = await open({ phone: true });
    await load(p, 'loot', loot(600, 2));
    await press(p, 'table_cell w000 stat_1'); // 1 of 600,000 or so: some runs never drop it
    await press(p, 'table_sim w000 stat_1');
    await tap(p, `all('.sim .track button')[2]`);
    await tap(p, `all('.sim .act')[0]`);
    const runs = await page(p), slow = await busy(p);
    check('drops: while 100,000 runs go on: at most 0.5 ms per frame for the page', slow <= 0.5 && !!runs.sim.busy, `${slow.toFixed(3)}, ${runs.sim.busy}`);
    await press(p, 'to_cell');
    const left = await page(p);
    await press(p, 'table_sim w000 stat_1');
    const again = await page(p);
    check('drops: 返回 works meanwhile, and the runs are there when it is opened again', left.view === 'cell' && again.sim.busy?.[1] === 100000, `${left.view}, ${again.sim.busy}`);
    await tap(p, `all('.sim .track button')[0]`);
    check('drops: another count stops them', !(await page(p)).sim.busy && (await page(p)).sim.can, JSON.stringify((await page(p)).sim));
    // a finger rests on 執行 while the way back is taken, then on 99 % while the table changes
    await p.touch('touchStart', [await find(p, `all('.sim .act')[0]`)]);
    await press(p, 'to_cell');
    await press(p, 'table_sim w000 stat_1');
    await p.touch('touchEnd', []); await p.step(4);
    const still = !(await page(p)).sim.busy;
    await tap(p, `all('.sim .act')[0]`);
    await finish(p);
    await p.touch('touchStart', [await find(p, `all('.sim .worst')[0]`)]);
    await p.line('table_set loot w009 stat_1 500'); await p.step(4);
    await p.touch('touchEnd', []); await p.step(4);
    const stale = await page(p);
    check('drops: a finger on a button that went away or whose numbers did presses nothing', still && stale.view === 'sim' && !stale.sim.got, `${still} ${stale.view} ${JSON.stringify(stale.sim)}`);
    await press(p, 'undo');
    await tap(p, `all('.sim .act')[0]`);
    await finish(p);
    await tap(p, `all('.sim .worst')[0]`);
    const up = await busy(p);
    check('drops: a run of 100,000: at most 0.5 ms per frame', up <= 0.5, up.toFixed(3));
    const info = await p.js(`(async () => { const l = ${LIST}; let most = 0, gaps = 0; for (let i = 0; i <= 40; i++) { l.scrollTop = (l.scrollHeight - l.clientHeight) * ((i * 17) % 41) / 40; ${frames}; game.step(1, false); ${frames}; most = Math.max(most, l.querySelectorAll('.row').length);
      const r = l.getBoundingClientRect(), a = l.querySelector('.all').getBoundingClientRect(); for (let y = Math.max(r.top, a.top) + 3; y < Math.min(r.bottom, innerHeight, a.bottom) - 3; y += 9) gaps += ![...l.querySelectorAll('.row')].some((e) => { const q = e.getBoundingClientRect(); return y >= q.top - 1 && y <= q.bottom + 1; }); } l.scrollTop = 1e9; ${frames}; game.step(3, false); return [most, gaps, l.clientHeight, l.scrollHeight]; })()`);
    const wrong = await p.js(SHOWS), end = await page(p);
    check('drops: at most 61 rows on the page, none missing in 41 places, the end as the module says', end.drops.count === 25000 && info[0] <= 61 && info[1] === 0 && !wrong.length && end.drops.rows.at(-1)[0] === 99997, `${info}; ${end.drops.count}; ${wrong.slice(0, 2).join('; ')}`);
    done('drops', p);
  }

  /** 640 x 360, at normal text and twice as large: the numbers of a run in which some never drop, and names too long for four in a row. */
  async function small_sim() {
    const LONG = Object.fromEntries(Object.entries(loot(600, 2)).map(([name, text]) => [name, text.replaceAll(/"(?:item|劍) (\d+)"/g, '"傳說級火焰劍 $1"')]));
    for (const query of ['', '&textscale=2']) {
      const p = await open({ phone: true, width: 640, height: 360, query }), at = query ? 'small, text at 200 %' : 'small';
      await load(p, 'loot', LONG);
      await press(p, 'table_cell w000 stat_1');
      await press(p, 'table_sim w000 stat_1');
      await press(p, 'table_runs 1000');
      await press(p, 'table_run');
      await finish(p);
      const looks = await p.js(`(() => { const el = document.querySelector('.sim'), texts = [...el.querySelectorAll('dt, dd, .never')]; return [el.scrollHeight - el.clientHeight, texts.filter((e) => !e.textContent || e.scrollWidth > e.clientWidth + 1 || e.getBoundingClientRect().height > 1.5 * parseFloat(getComputedStyle(e).lineHeight)).map((e) => e.textContent).join(), el.querySelector('.never').textContent]; })()`);
      check(`${at}: 模擬掉落 with 未掉落: ${query ? 'no number breaks' : 'all of it is on screen, no number breaks'}`, (query || looks[0] <= 0) && looks[1] === '' && /^未掉落 \d+$/.test(looks[2]), looks.join('; '));
      await press(p, 'table_worst');
      await p.step(3);
      const names = await p.js(`(() => { const all = [...document.querySelectorAll('.drops b')]; return [all.length, all.filter((e) => e.scrollWidth > e.clientWidth + 1).length]; })()`);
      check(`${at}: long names in the list of drops are whole`, names[0] > 8 && names[1] === 0, names.join());
      const tree = (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored), rows = tree.filter((n) => n.role?.value === 'group' && /^1 傳說級火焰劍 \d+，2 /.test(n.name?.value ?? ''));
      check(`${at}: a row of drops is heard as text, not as a button`, rows.length === 1, tree.filter((n) => /^1 /.test(n.name?.value ?? '')).map((n) => `${n.role?.value} ${n.name.value}`).join());
      done(at, p);
    }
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
    await press(p, 'table_done');
    await press(p, 'table_cell w002 weight');
    await press(p, 'table_sim w002 weight');
    await press(p, 'table_runs 1000');
    await press(p, 'table_run');
    await finish(p);
    const all = (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored).map((n) => ({ role: n.role?.value, name: n.name?.value ?? '', on: n.properties?.find((q) => q.name === 'pressed')?.value.value }));
    const says = (name, on) => all.some((n) => n.name === name && /button/i.test(n.role) && (on === undefined || n.on === on));
    check('heard: 模擬掉落: the counts and which is chosen, 執行, the 99 %, the picture in words', says('1000 次', 'true') && says('1 萬次', 'false') && says('執行') && says('99 % 4650 次') && all.some((n) => /^掉落所需次數：中位數 \d+ 次，90 % \d+ 次，99 % 4650 次，平均 [\d.]+ 次$/.test(n.name)), all.map((n) => `${n.role} ${n.name}`).join(' | ').slice(-900));
    done('heard', p);
  }

  async function rows() {
    const none = { 'loot.table': 'ludens-table 1 schema 1\n', 'loot.schema': FILES['loot.schema'] };
    for (const [label, files, want] of [['600 rows', FILES, 600], ['no row', none, 0]]) {
      const p = await open({ phone: true });
      await load(p, 'loot', files);
      const count = async () => parseInt((await page(p)).note), bad = [], from = lines(await p.state()).length;
      const look = async (at) => { for (const t of [...await p.js(SHOWS), ...await p.js(FITS)]) bad.push(`${at}: ${t}`); };
      const field = `all('.edit small + input')[0]`, act = (t) => `all('.act').find((b) => b.textContent === '${t}')`;
      const seen = (id) => p.js(`[...document.querySelectorAll('.page.table .row > :first-child')].some((e) => { const r = e.getBoundingClientRect(), l = ${LIST}.getBoundingClientRect(); return e.textContent === '${id}' && r.top >= l.top - 1 && r.bottom <= l.bottom + 1; })`);
      await p.js(`${LIST}.scrollTop = 1e9`); await p.sleep(100); await p.step(4);
      await tap(p, `all('.new')[0]`); await look('a new row');
      const next = (await page(p)).row.next;
      await tap(p, act('加一列')); await p.sleep(100); await p.step(4); await look('added');
      check(`rows: ${label}: 加一列 adds ${next} at the end and shows it`, await count() === want + 1 && await seen(next), `${await count()} ${await seen(next)}`);
      await tap(p, `all('.row').find((r) => r.firstChild.textContent === '${next}').firstChild`); await look('its page');
      // typed: kept when the field is left, refused, corrected; Enter only closes the keyboard
      const before = lines(await p.state()).length;
      await tap(p, field); await write(p, 'a b'); await key(p, 'Enter', 'Enter', 13);
      const kept = await p.js(`(() => { const i = document.querySelector('.page.table .edit small + input'); return [i.value, document.activeElement === i, i.ariaInvalid]; })()`);
      check(`rows: ${label}: Enter sends nothing and keeps what is typed`, kept.join() === 'a b,false,' && lines(await p.state()).length === before, `${kept}`);
      for (const [text, why] of [['a b', '只能用'], ['x.y', '只能用'], [next, '已經有'], ['schema', 'schema'], ['劍', '只能用']]) {
        await tap(p, field); await write(p, text); await tap(p, act('複製'));
        const got = await p.js(`(() => { const i = document.querySelector('.page.table .edit small + input'); return [i.value, i.ariaInvalid]; })()`), { warn, note } = await page(p);
        check(`rows: ${label}: ${text} is refused, marked and kept`, got.join() === `${text},true` && warn && note.includes(why), `${got} ${note}`);
      }
      await tap(p, field); await write(p, '');
      check(`rows: ${label}: no id, no copy`, await p.js(`[...document.querySelectorAll('.page.table .act')].find((b) => b.textContent === '複製').disabled`));
      await tap(p, field); await write(p, 'x'.repeat(70));
      const most = await p.js(`document.querySelector('.page.table .edit small + input').value.length`);
      await tap(p, act('複製')); await p.sleep(100); await p.step(4); await look('a long id');
      check(`rows: ${label}: an id of 64 at most, and the copy is on the page`, most === 64 && await count() === want + 2 && await seen('x'.repeat(64)), `${most} ${await count()}`);
      // the longest id there is, its proposal; what was typed goes with the page
      await press(p, `table_row ${'x'.repeat(64)}`);
      const longest = (await page(p)).row.next;
      await tap(p, field); await write(p, next); await tap(p, act('複製')); await press(p, 'to_table'); await press(p, `table_row ${'x'.repeat(64)}`);
      const again = await p.js(`(() => { const i = document.querySelector('.page.table .edit small + input'); return [i.value, i.ariaInvalid]; })()`);
      check(`rows: ${label}: the proposal for the longest id is one that can be used, and is there again when the page is`, longest.length === 64 && /x2$/.test(longest) && again.join() === `${longest},`, `${longest} ${again}`);
      // a keyboard that leaves 190 px: what makes the copy stays, 刪除 is not under the field
      const [w0, h0] = await p.js('[innerWidth, innerHeight]');
      await tap(p, field); await p.resize(w0, 190); await p.js(`dispatchEvent(new Event('resize'))`); await p.sleep(100); await p.step(5);
      const near = await p.js(`[...document.querySelectorAll('.page.table .act')].filter((b) => { const r = b.getBoundingClientRect(); return r.height && r.bottom <= innerHeight + 1; }).map((b) => b.textContent).join()`);
      check(`rows: ${label}: over a keyboard: 複製 without 刪除`, near === '複製', near);
      await p.resize(w0, h0); await p.js(`document.activeElement.blur(); dispatchEvent(new Event('resize'))`); await p.sleep(100); await p.step(5);
      await press(p, 'to_table'); await p.js(`${LIST}.scrollTop = 1e9`); await p.sleep(100); await p.step(4);
      // the last one away: the grid stays filled; a double tap on 刪除 deletes one
      await tap(p, `all('.row').at(-1).firstChild`);
      const at = await find(p, act('刪除')); await p.tapAt(...at); await p.tapAt(...at); await p.step(4);
      if ((await page(p)).view !== 'grid') await press(p, 'to_table'); // the second tap is on what came under the finger
      await look('deleted');
      check(`rows: ${label}: 刪除 twice in a hurry deletes one`, await count() === want + 1, `${await count()}`);
      // an open page whose entry goes away with 復原
      await press(p, `table_row ${next}`); await press(p, 'undo'); await press(p, 'undo'); await press(p, 'undo'); await look('undone');
      check(`rows: ${label}: 復原 takes the row away, and its page with it`, (await page(p)).view === 'grid' && await count() === want, `${(await page(p)).view} ${await count()}`);
      await press(p, 'redo'); await press(p, `table_row ${next}`); await press(p, 'play'); await p.step(3);
      const off = await p.js(`[...document.querySelectorAll('.page.table :is(.edit small + input, .act)')].filter((e) => e.getClientRects().length).map((e) => e.disabled).join()`);
      check(`rows: ${label}: nothing to press on it while playing`, off === 'true,true,true', off);
      await press(p, 'stop');
      check(`rows: ${label}: the page shows what the module says`, !bad.length, bad.slice(0, 5).join('; '));
      if (outDir) await p.shot(`${outDir}/rows_${want}.png`);
      done(`rows ${label}`, p);
    }
  }

  async function slide() {
    const p = await open(), up = {
      'waves.table': 'ludens-table 1 schema 1\nwaves.first.every = 20\nwaves.first.tint = 1 0.5 0\nwaves.high.every = 900\n',
      'waves.schema': 'ludens-schema 1\nwaves.schema.version = 1\nwaves.schema.every.kind = integer\nwaves.schema.every.default = 9\nwaves.schema.every.min = 0\nwaves.schema.every.max = 600\n'
        + 'waves.schema.tint.kind = vector\nwaves.schema.tint.size = 3\nwaves.schema.tint.default = 1 1 1\nwaves.schema.tint.min = 0\nwaves.schema.tint.max = 1\n',
    };
    await load(p, 'waves', up);
    await press(p, 'table_cell first every');
    const track = (i = 0) => p.js(`(() => { const r = [...document.querySelectorAll('.page.table .slide .track')][${i}].getBoundingClientRect(); return [r.x, r.y + r.height / 2, r.width]; })()`);
    const text = async () => { await p.js(`(async () => { ${frames}; })()`); await p.step(2); const w = await p.js(SHOWS); return `${(await page(p)).cell?.text}${w.length ? ` BUT ${w[0]}` : ''}`; }; // a move comes with the browser's next frame
    const count = async () => { const s = await p.state(); return [lines(s).length, s.ui.undos ?? 0]; };
    const [x, y, w] = await track(), from = lines(await p.state()).length, touch = (type, ...at) => p.touch(type, at), seen = [];
    await touch('touchStart', [x + w * 0.1, y]);
    for (const at of [0.2, 0.3, 0.5]) { await touch('touchMove', [x + w * at, y]); seen.push(await text()); }
    check('slide: the number follows the finger', seen.map((t) => Math.abs(parseInt(t) - [120, 180, 300][seen.indexOf(t)]) <= 2).join() === 'true,true,true' && !seen.join().includes('BUT'), seen.join());
    await touch('touchMove', [x + w + 200, y]);
    const end = await text();
    await touch('touchEnd');
    check('slide: a finger beyond the end is at the end; the drag is one line', end === '600' && (await count())[0] === from + 1, `${end} ${await count()}`);
    await press(p, 'undo');
    check('slide: one 復原 takes it back', await text() === '20', await text());
    await touch('touchStart', [x + w * 0.5, y]);
    await touch('touchMove', [x + w * 0.6, y]);
    await text(); // until the move is there: with none, nothing is left to take away
    await touch('touchCancel');
    check('slide: a drag the system takes away leaves the value', await text() === '20', await text());
    await touch('touchStart', [x + w * 0.5, y]);
    await touch('touchMove', [x + w * 0.6, y]);
    await text(); // until the move is there: with none, 復原 takes back the step before the drag
    await press(p, 'undo');
    await touch('touchMove', [x + w * 0.9, y]);
    await touch('touchEnd');
    check('slide: 復原 under the finger ends the drag', await text() === '20', await text());
    await touch('touchStart', [x + w * 0.25, y]);
    await p.touch('touchStart', [[x + w * 0.25, y], [x + w * 0.8, y]]);
    await p.step(2);
    await p.touch('touchEnd', [[x + w * 0.25, y]]);
    await touch('touchEnd');
    const two = parseInt(await text());
    check('slide: a second finger does nothing', Math.abs(two - 150) <= 2, `${two}`);

    await press(p, 'undo');
    const journal = async () => { const st = await p.state(); return JSON.stringify([lines(st), st.ui.redos ?? st.redos ?? (await p.js(`!document.querySelector('[aria-label="重做"]')?.disabled`))]); };
    const quiet = await journal(), knob = x + w * 20 / 600;
    for (const last of ['touchEnd', 'touchCancel']) { await touch('touchStart', [knob + 9, y]); await p.step(3); await touch(last); await p.step(3); }
    await touch('touchStart', [x + w * 0.7, y]); await touch('touchMove', [x + w * 0.7 + 2, y - 60]); await p.step(3); await touch('touchCancel');
    check('slide: a touch on the knob, and a scroll that starts on the slider, change nothing, 重做 neither', await journal() === quiet && quiet.endsWith('true]') && await text() === '20', `${(await journal()).slice(-60)} ${await text()}`);
    await touch('touchStart', [knob + 9, y]);
    await touch('touchMove', [knob + 9 + w / 4, y]);
    const held9 = parseInt(await text());
    await touch('touchCancel');
    check('slide: the knob keeps its place under the finger', Math.abs(held9 - 170) <= 2, `${held9}`);
    await text(); // the knob is back where it was
    await touch('touchStart', [x + w * 0.25, y]);
    await touch('touchEnd');
    const focus = () => p.js(`document.querySelector('.page.table .slide .track').focus()`), before = lines(await p.state()).length;
    await focus();
    for (let i = 0; i < 6; i++) await p.send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'ArrowRight', code: 'ArrowRight', windowsVirtualKeyCode: 39, autoRepeat: i > 0 });
    await p.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'ArrowRight', code: 'ArrowRight', windowsVirtualKeyCode: 39 });
    const held = await text(), one = lines(await p.state()).length - before;
    await key(p, 'End', 'End', 35);
    const most = await text();
    await key(p, 'Home', 'Home', 36);
    check('slide: an arrow held down is one step of 復原; Home and End', held === `${two + 6}` && one === 1 && most === '600' && await text() === '0', `${held} ${one} ${most} ${await text()}`);
    await p.send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'End', code: 'End', windowsVirtualKeyCode: 35 });
    await key(p, 'Escape', 'Escape', 27);
    await p.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'End', code: 'End', windowsVirtualKeyCode: 35 });
    check('slide: Esc takes the key back and leaves the page', await text() === '0', await text());

    await press(p, 'table_done');
    await press(p, 'table_cell high every');
    check('slide: a number out of range has its knob at the end', await text() === '900', await text());
    await press(p, 'table_done');
    await press(p, 'table_cell first tint');
    const [x1, y1, w1] = await track(1);
    await touch('touchStart', [x1 + w1 * 0.25, y1]);
    await touch('touchEnd');
    const vector = await text();
    const heard = (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored && n.role?.value === 'slider').map((n) => `${n.name?.value} ${n.value?.value}`);
    check('slide: a vector has one a component, and says which', vector === '1 0.25 0' && heard.join() === 'tint x 1,tint y 0.25,tint z 0', `${vector} ${heard}`);
    await press(p, 'table_done');
    await press(p, 'table_cell first every');
    await press(p, 'play');
    await p.step(5);
    await touch('touchStart', [x + w * 0.5, y]);
    for (let i = 0; i < 5; i++) { await touch('touchMove', [x + w * (0.5 + i / 50), y]); await p.step(2); }
    await touch('touchEnd');
    const live = parseInt(await text()), s = await p.state();
    await press(p, 'stop');
    check('slide: while playing it changes at once, and 停止 offers to keep it', Math.abs(live - 348) <= 2 && (await page(p)).cell.text === '0' && !!s, `${live} ${(await page(p)).cell.text}`);
    done('slide', p);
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
  return { tables, big, typed, follow, odd, drops, small_sim, table_rows: rows, table_slide: slide, told_table: read_out, windows };
}
