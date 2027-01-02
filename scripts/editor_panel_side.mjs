// The parts of editor_panel_check.mjs for 顯示與鎖定, 說明, 問題, 合併 and 效能 (editor/web/side.mjs), each in its own Chrome:
//   pages       every step of tests/data/editor_pages_taps.txt, recorded when the module still drew these pages, changes the same
//   many        600 problems and 200 conflicts: at most 61 rows on the page, none missing in view, ms per frame; 顯示與鎖定 too
//   rests       a finger that is down on a row while the list changes, a draft is replaced or the page goes away presses nothing else
//   heat        效能 while playing: ms per frame, a finger on a group that moves or goes away, every group can be seen
//   told_pages  what a screen reader is told, and what is off while playing
//   side_windows  every page in every window of the part `sizes`: the rules of the part `fits`, and the page shows what the module says
import { readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';
import { FITS } from './editor_panel_lists.mjs';
import { TALK } from './editor_panel_sheets.mjs';

// Six problems: lines that name no body, a dialogue that does not end. The first three have a button.
const SHEET = ['event 0', 'when below @999 -4', 'do sound 3', 'do remove @-1', 'event 1', 'when touching @396 @406', 'do remove @5000'];
const TALKS = [...TALK, '=== alone', 'hero: 沒有人來。', '* 走 ? key >= 1 -> alone'];
// What the draft changes, and what the open scene changes of the same bodies
const row = (n, x) => Array.from({ length: n }, (_, i) => `set_body x ${x(i)} ${200 + i}`);
const THEIRS = { one: ['set_body x 7.5 396'], three: ['set_body x 7.5 396', 'set_body y 8.5 397', 'set_body mass 4 398', 'set_body x 2.25 300'], many: row(40, (i) => i / 4 + 1), most: row(200, (i) => i / 4 + 1) };
const MINE = { one: ['set_body x 6 396'], three: ['set_body x 6 396', 'set_body y 6 397', 'set_body mass 9 398'], many: row(40, (i) => -i / 4 - 1), most: row(200, (i) => -i / 4 - 1) };

// Where the page shows something else than the module says: a list of messages
const SHOWS = `(() => {
  const { page } = JSON.parse(game.pagePanel()).panel ?? {}, out = [];
  const root = page && document.querySelector('.page.' + page.is), seen = (e) => e.getClientRects().length > 0;
  if (!root || !seen(root)) return ['the page is not up'];
  const all = (q) => [...root.querySelectorAll(q)].filter(seen), on = (b) => +(b.getAttribute('aria-pressed') === 'true');
  const same = (what, is, want) => { if (JSON.stringify(is) !== JSON.stringify(want)) out.push(what + ': ' + JSON.stringify(is) + ', not ' + JSON.stringify(want)); };
  same('the title', all('h2').map((e) => e.textContent), [page.name]);
  const rows = all('.row').sort((a, b) => a.getAttribute('aria-posinset') - b.getAttribute('aria-posinset')), text = (e) => e?.textContent ?? '';
  if (page.is === 'filter') same('the kinds', all('.kind').map((e) => [text(e.querySelector('b')), +text(e.querySelector('small')), ...[...e.querySelectorAll('button')].map(on)]), page.list.map(([, name, count, is]) => [name, count, +(is === 1), +(is === 2)]));
  if (page.is === 'check') same('the problems', rows.map((r) => [text(r.querySelector('span')), +r.firstElementChild.classList.contains('error'), text(r.querySelector('.fix'))]), page.list.rows);
  if (page.is === 'check') same('沒有問題', all('.empty').length, +(page.list.count === 0));
  if (page.is === 'merge') same('the conflicts', rows.map((r) => [text(r.querySelector('span')), [...r.querySelectorAll('i b')].findIndex((b) => b.classList.contains('on'))]), page.list.rows);
  if (page.is === 'merge') same('the buttons', all('.bar button').map(text), page.list.count > 1 ? ['全用目前', '全用草稿', '套用'] : ['套用']);
  if (page.is === 'heat') {
    same('the times', all('.times').map(text), [page.list.times]);
    same('沒有接觸', all('.empty').length, +(page.list.count === 0));
    same('how many', all('h3').map(text), page.list.count ? ['碰撞群組 ' + page.list.count] : []);
    same('the groups', all('.row').map((r) => [text(r.querySelector('span')), text(r.querySelector('small')), on(r.firstElementChild)]), page.list.groups.map(([, name, points, ms, , on]) => [name, '接觸 ' + points + '　' + ms + ' ms', on]));
    const wide = all('.row').map((r) => r.querySelector('i').getBoundingClientRect().width / (r.getBoundingClientRect().width || 1));
    if (page.list.groups.some(([, , , , share], i) => Math.abs(wide[i] - share * wide[0]) > 0.01)) out.push('the bars are ' + wide);
  }
  if (page.is === 'help') same('the text', [...root.querySelectorAll('h3, dt, dd, dl ~ div > div')].map(text), page.list.flatMap(([name, lines]) => [name, ...lines.flat()]));
  return out;
})()`;

/** `check`, `done`, `cost`, `button`, `eachWindow`, `record` are editor_panel_check.mjs's own. */
export function sideParts({ base, root, outDir, check, done, cost, button, eachWindow, record }) {
  const HALL = fetch(`${base}/hall.scene`).then((r) => r.text());
  const scene = async (name) => (await HALL) + (name === 'spawns' ? ['event 0', 'when tick_mod 6', 'do spawn_sphere b 0 5 0 .3 1', 'do remove @-1'].map((l, i) => `sheet.${i + 1} = ${l}\n`).join('') : name === 'crowd' || name === 'same' ? Array.from({ length: 601 }, (_, i) => `sheet.${i + 1} = ${i ? `do remove @${name === 'same' ? -1 : 1000 + i}` : 'event 0'}\n`).join('') : name === 'bad' ? [...SHEET.map((l, i) => `sheet.${i + 1} = ${l}\n`), ...TALKS.map((l, i) => `dialogue.${i + 1} = ${l}\n`)].join('') : '');
  // The browser's file dialogs: `__open` answers the next one, once `__wait` lets it; `__saved` holds the bytes of the last file written
  const PICKERS = `(() => { window.__saved = null; window.__open = null;
    window.showSaveFilePicker = async ({ suggestedName }) => ({ name: suggestedName, createWritable: async () => { const parts = []; return { write: async (b) => { parts.push(b); }, close: async () => { window.__saved = [...new Uint8Array(await new Blob(parts).arrayBuffer())]; } }; } });
    window.showOpenFilePicker = async () => { await window.__wait; if (!window.__open) throw new DOMException('no', 'AbortError'); const [name, data] = window.__open, f = new File([new Uint8Array(data)], name); return [{ name, getFile: async () => f }]; }; })()`;
  const open = async (name, { query = '', ...more } = {}) => {
    const p = await openPage({ chrome: process.argv[2], url: `${base}/index.html?offscreen&manual&nomusic&scenefile=side.scene${query}`, density: 2, draw: false, files: { 'side.scene': await scene(name) }, ...more });
    await p.js(PICKERS);
    for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
    await p.step(5); // the page's buttons come with the first frames
    return { ...p, tapAt: p.tap };
  };
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const run = async (p, line) => { await p.js(`(() => { try { game.console(${JSON.stringify(line)}); } catch (e) {} })()`); await p.step(2); }; // what is refused is said on the page
  const menu = async (p, name) => { await press(p, 'more'); await p.tapAt(...await p.item(name)); await p.step(3); };
  /** What `q`, an expression of `all(selector)`, finds: brought into view, and its middle. */
  const find = (p, q) => p.js(`(() => {
    const all = (q) => [...document.querySelectorAll('.page ' + q)].filter((e) => e.getClientRects().length), e = ${q};
    if (!e || e.disabled) return false;
    e.scrollIntoView({ block: 'nearest' });
    const r = e.getBoundingClientRect();
    return [r.x + r.width / 2, r.y + r.height / 2];
  })()`);
  const tap = async (p, q) => { const at = await find(p, q); if (at) await p.tapAt(...at); await p.step(3); return at; };
  /** 匯出草稿; from then on the scene and a draft made of the same file have a common start. */
  const share = async (p) => { await p.js('window.__saved = null; 0'); await menu(p, '匯出草稿'); for (let i = 0; i < 100 && !(await p.js('!!window.__saved')); i++) { await p.sleep(50); await p.step(1); } await p.step(5); };
  const drafts = new Map();
  /** The file that another editor with the same scene would write once it had changed the lines THEIRS of `name`. */
  const draft = (name, of) => drafts.get(name + of) ?? drafts.set(name + of, (async () => {
    const p = await open(of);
    await share(p);
    for (const line of THEIRS[name]) await run(p, line);
    await share(p);
    const data = await p.js('window.__saved');
    done(`draft ${name}`, p);
    return data;
  })()).get(name + of);
  const pick = async (p, name, { meanwhile = null, of = 'none' } = {}) => { // `meanwhile` happens before the dialog is answered; `of`: the scene that is open
    await p.js(`window.__wait = ${meanwhile ? 'new Promise((r) => { window.__go = r; })' : 'null'}; window.__open = ${JSON.stringify(THEIRS[name] ? [`${name}.ludraft`, await draft(name, of)] : null)}; 0`);
    await menu(p, '合併草稿');
    if (meanwhile) { await meanwhile(); await p.js('window.__go(); 0'); }
    const opens = () => p.js(`(JSON.parse(game.pagePanel()).panel?.page ?? {}).name === '合併 · ${name}.ludraft'`);
    for (let i = 0; i < 60; i++) { await p.sleep(20); await p.step(1); if (i > 5 && (!THEIRS[name] || await opens())) break; }
    await p.step(3);
  };
  const lines = (s) => s.journal.filter((l) => !/^tick /.test(l));

  const KEYS = ['panel', 'tab', 'filter_open', 'help_open', 'check_open', 'merge_open', 'heat_open', 'sheet_open', 'sheet_doc', 'table_open', 'pop', 'checks', 'check_errors', 'heat_groups'];
  async function pages() {
    const values = (s) => ({ playing: s.playing, undo: s.can_undo, redo: s.can_redo, sel: s.selection.length, ...Object.fromEntries(KEYS.map((k) => [k, s.ui[k]])), filter: s.ui.filter.join('') });
    const changes = (a, b) => {
      const was = values(a), is = values(b), out = Object.keys(is).filter((k) => was[k] !== is[k]).map((k) => `${k} ${is[k]}`);
      out.push(...lines(b).slice(lines(a).length).map((l) => `"${l}"`));
      if (JSON.stringify(a.ui.clicks) !== JSON.stringify(b.ui.clicks)) out.push(`(${b.ui.clicks.at(-1)})`);
      if (!b.playing && a.hash !== b.hash) out.push(`#${b.hash.slice(-6)}`);
      if (JSON.stringify(a.messages) !== JSON.stringify(b.messages)) out.push(`SAID ${b.messages.at(-1)}`);
      return out.join(', ');
    };
    const flows = [];
    for (const [at, row] of readFileSync(new URL('tests/data/editor_pages_taps.txt', root), 'utf8').split('\n').entries()) {
      if (!row || row[0] === '#') continue;
      if (row.startsWith('open ')) flows.push([row.slice(5)]); else flows.at(-1).push([at, row]);
    }
    await Promise.all(flows.map(async ([name, ...steps], flow) => {
      const p = await open(name);
      let was = await p.state(), bad = 0;
      for (const [i, [line, row]] of steps.entries()) {
        const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' '), n = Number(rest[0]);
        let found = true;
        if (verb === 'scene') await p.tapAt(...rest.map(Number));
        else if (verb === '>') await run(p, what);
        else if (verb === 'menu') await menu(p, what);
        else if (verb === 'share') await share(p);
        else if (verb === 'frames') await p.step(n - 3); // three more come below
        else if (verb === 'mine') for (const l of MINE[what]) await run(p, l);
        else if (verb === 'pick') await pick(p, what);
        else if (verb === 'top' || verb === 'play') await p.tapAt(...await p.js(`(() => { const r = ${verb === 'play' ? button('tools', was.playing ? '停止' : '試玩') : button('top', what)}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`));
        else if (verb === 'close') await p.tapAt(...await p.js(`(() => { const r = [...document.querySelectorAll('.close button')].find((b) => b.getClientRects().length).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`));
        else found = await tap(p, { filter: `all('.kind')[${n}].querySelectorAll('button')[${rest[1]}]`, problem: `all('.row > :first-child').at(${what === 'last' ? -1 : n})`, fix: `all('.fix')[${n}]`, perf: `all('.bar .act')[0]`,
          conflict: `all('.row > :first-child')[${n}]`, group: `all('.row > button')[${n}]`, ours: `all('.bar .act')[0]`, theirs: `all('.bar .act')[1]`, apply: `all('.bar .act').at(-1)` }[verb]);
        await p.step(3);
        const is = await p.state(), got = changes(was, is);
        was = is;
        // a button that is off is not there to be tapped: right where the step changes nothing
        const kept = got !== want && found && record('editor_pages_taps.txt', line, `${step} = ${got}`);
        if (!kept && (got !== want || (!found && want))) { check(`pages: step ${i + 1} of flow ${flow + 1} \`${step}\``, false, `${found ? got : 'no such button'}, not ${want}`); if (++bad > 3) break; }
        if (is.ui.panel && (is.ui.filter_open || is.ui.help_open || is.ui.check_open || is.ui.merge_open || is.ui.heat_open)) for (const t of await p.js(SHOWS)) { check(`pages: after step ${i + 1} of flow ${flow + 1} \`${step}\``, false, t); if (++bad > 3) break; }
      }
      check(`pages: ${steps.length} steps change what they changed when the module drew the pages`, bad === 0, was.hash);
      done('pages', p);
    }));
  }

  const LIST = `[...document.querySelectorAll('.page .list')].find((l) => l.getClientRects().length)`;
  async function many() {
    const frame = async (p, name) => { const ms = await cost(p, 'game.step(1, false);', 0.5); check(`many: ${name}: at most 0.5 ms per frame`, ms <= 0.5, ms.toFixed(3)); };
    const rows = async (p, name, count) => {
      const frames = `await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))`;
      const [most, gaps, n] = await p.js(`(async () => { const l = ${LIST}; let most = 0, gaps = 0; for (let i = 0; i <= 40; i++) {
        l.scrollTop = (l.scrollHeight - l.clientHeight) * ((i * 17) % 41) / 40; ${frames}; game.step(1, false); ${frames}; most = Math.max(most, l.querySelectorAll('.row').length);
        const r = l.getBoundingClientRect(), a = l.querySelector('.all').getBoundingClientRect(); for (let y = Math.max(r.top, a.top) + 3; y < Math.min(r.bottom, a.bottom) - 3; y += 9) gaps += !document.elementFromPoint(r.left + r.width / 2, y)?.closest('.row'); }
        l.scrollTop = 1e9; ${frames}; game.step(3, false); return [most, gaps, JSON.parse(game.pagePanel()).panel.page.list.count]; })()`);
      const wrong = await p.js(SHOWS);
      check(`many: ${name}: at most 61 rows on the page, none missing in 41 places, the end as the module says`, n === count && most <= 61 && gaps === 0 && !wrong.length, `${n} of ${count}, ${most} rows, ${gaps} missing; ${wrong.slice(0, 2).join('; ')}`);
      await p.js(`${LIST}.scrollTop = 0`); await p.step(3);
    };
    const p = await open('none', { phone: true });
    await press(p, 'filter');
    await frame(p, '顯示與鎖定');
    done('many kinds', p);
    const c = await open('crowd', { phone: true });
    await press(c, 'checks');
    await rows(c, '問題', 600);
    await frame(c, '600 problems');
    done('many problems', c);
    const m = await open('none', { phone: true });
    await share(m);
    for (const l of MINE.most) await run(m, l);
    await pick(m, 'most');
    await rows(m, '合併', 200);
    await frame(m, '200 conflicts');
    done('many conflicts', m);
  }

  async function rests() {
    const seen = [];
    const rest = async (p, q, meanwhile) => { // a finger goes down on `q`, `meanwhile` happens, it lifts: what that changed
      await p.touch('touchStart', [await find(p, q)]);
      await meanwhile();
      const was = await p.state();
      await p.touch('touchEnd', []); await p.step(4);
      const is = await p.state();
      return JSON.stringify([was.ui.clicks, lines(was), was.ui.check_open, was.ui.merge_open]) === JSON.stringify([is.ui.clicks, lines(is), is.ui.check_open, is.ui.merge_open]);
    };
    const c = await open('same', { phone: true }); // each line has the same problem: with line 2 gone, line 3 is the one called "line 2"
    await press(c, 'checks');
    const same = await c.js(`JSON.parse(game.pagePanel()).panel.page.list.rows[0][0]`);
    seen.push(await rest(c, `all('.fix')[0]`, () => press(c, `check_fix ${same}`)));
    seen.push(await rest(c, `all('.row > :first-child')[0]`, () => press(c, `check_fix ${same}`)));
    seen.push(same === await c.js(`JSON.parse(game.pagePanel()).panel.page.list.rows[0][0]`));
    done('rests in many', c);
    const s = await open('spawns', { phone: true }), went = []; // a body every 6 ticks, and the problems stay what they are
    for (const q of [`all('.row > :first-child')[0]`, `all('.act')[0]`]) {
      if (!(await s.state()).ui.check_open) await press(s, 'checks');
      await press(s, 'play');
      const n = (await s.state()).bodies.length;
      await s.touch('touchStart', [await find(s, q)]); await s.step(20);
      const more = (await s.state()).bodies.length > n;
      await s.touch('touchEnd', []); await s.step(4);
      went.push(more && !(await s.state()).ui.check_open);
      await press(s, 'stop');
      if ((await s.state()).ui.heat_open) await press(s, 'check_heat');
    }
    check('rests: bodies that come while playing take no finger off 問題', went.every(Boolean), went.join());
    done('rests while bodies come', s);
    const p = await open('bad', { phone: true });
    await press(p, 'checks');
    const first = (await p.js(`JSON.parse(game.pagePanel()).panel.page.list.rows[0][0]`));
    seen.push(await rest(p, `all('.fix')[0]`, () => press(p, `check_fix ${first}`))); // the row under the finger is repaired: another takes its place
    seen.push(await rest(p, `all('.row > :first-child')[0]`, () => press(p, 'undo')));
    seen.push(await rest(p, `all('.fix')[0]`, () => press(p, 'play')));
    await press(p, 'stop');
    seen.push(await rest(p, `all('.row > :first-child')[1]`, () => press(p, 'filter')));
    seen.push(await rest(p, `all('.kind button')[0]`, () => press(p, 'checks')));
    check('rests: a finger on a row, a repair or a lock that went away or is off presses nothing', seen.every(Boolean), seen.join());
    done('rests', p);
    const m = await open('none', { phone: true });
    await share(m);
    for (const l of MINE.three) await run(m, l);
    await pick(m, 'three');
    const swaps = async () => (await m.state()).ui.clicks.filter((c) => c.startsWith('merge_swap')).length;
    await pick(m, 'one', { meanwhile: async () => m.touch('touchStart', [await find(m, `all('.row > :first-child')[0]`)]) }); // the same body in another draft
    await m.touch('touchEnd', []); await m.step(4);
    const held = await swaps();
    await tap(m, `all('.row > :first-child')[0]`);
    check('rests: nor one on a conflict when another draft is opened; the next tap counts', held === 0 && (await swaps()) === 1, `${held}, ${await swaps()}`);
    done('rests in a merge', m);
  }

  async function heat() {
    const p = await open('none', { phone: true }), groups = () => p.js(`JSON.parse(game.pagePanel()).panel.page.list.groups`), picks = async () => (await p.state()).ui.clicks.filter((c) => c.startsWith('heat_pick')).length;
    await press(p, 'checks');
    await press(p, 'check_heat');
    await press(p, 'play');
    let held = 0, moved = 0;
    for (let i = 0; i < 30 && moved < 3; i++) { // a finger rests on a group while the first bodies land: another may take its place
      const n = (await groups()).length - 1, was = (await groups())[n][0], before = await picks();
      await p.touch('touchStart', [await find(p, `all('.row > button')[${n}]`)]);
      await p.step(4);
      const now = (await groups())[n]?.[0];
      await p.touch('touchEnd', []); await p.step(3);
      if (now !== was) { moved++; held += (await picks()) - before; }
    }
    check('heat: a finger on a row that another group took selects neither', moved > 0 && held === 0, `${moved} times, ${held} picks`);
    await p.js(`(() => { const real = game.pagePanel, said = []; for (let i = 0; i < 60; i++) { game.step(1, false); said.push(real()); } window.runs = 0; window.__real = real; game.pagePanel = () => { real(); return said[runs++ % 60]; }; })()`); // 60 real answers of the module in turn
    const up = await cost(p, `window.shell.panel.poll(); document.querySelector('.panel').getBoundingClientRect();`, 0.5);
    await p.js('game.pagePanel = window.__real; 0');
    check('heat: while playing: at most 0.5 ms per frame', up <= 0.5, up.toFixed(3));
    await press(p, 'pause');
    const all = await groups(), chosen = [];
    for (const i of all.keys()) { await tap(p, `all('.row > button')[${i}]`); const s = await p.state(); chosen.push(`${s.selection[0]}` === all[i][0] && (await groups())[i][5] === 1); }
    check('heat: paused, a tap on each of the groups selects it, the ones below the edge too', all.length === 5 && chosen.every(Boolean), chosen.join());
    done('heat', p);
    const q = await open('none', { phone: true, query: '&textscale=2' });
    await press(q, 'checks');
    await press(q, 'check_heat');
    await press(q, 'play');
    await q.step(60);
    await press(q, 'pause');
    const under = await q.js(`[...document.querySelectorAll('.heat .row > button')].filter((e) => e.getClientRects().length).map((e) => { const texts = [...e.children].filter((c) => c.tagName !== 'I').map((c) => c.getBoundingClientRect().bottom); return e.querySelector('i').getBoundingClientRect().top - Math.max(...texts); })`);
    check('heat: text at 200 %: the bars lie under the text', under.length > 1 && under.every((d) => d >= 0), under.map((d) => d.toFixed(1)).join());
    done('heat at 200 %', q);
  }

  async function told_pages() {
    let p = await open('bad');
    const tree = async () => (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored).map((n) => ({ role: n.role?.value, name: n.name?.value ?? '', on: n.properties?.find((q) => q.name === 'pressed')?.value.value, off: n.properties?.find((q) => q.name === 'disabled')?.value.value }));
    const buttons = async () => (await tree()).filter((n) => /button/i.test(n.role));
    await press(p, 'filter');
    await press(p, 'lock box');
    let b = await buttons();
    const of = (name) => b.find((n) => n.name === name);
    check('told_pages: 顯示與鎖定: whose lock and eye it is, and whether it is on', of('方塊，鎖住')?.on === 'true' && of('方塊，隱藏')?.on === 'false' && of('球，鎖住')?.on === 'false', JSON.stringify(b.slice(-10)));
    await press(p, 'checks');
    b = await buttons();
    check('told_pages: 問題: what is wrong, that it is an error, and what the button repairs', b.some((n) => n.name === '錯誤，事件表第 2 行：沒有物件 @999') && b.some((n) => n.name === '刪除，事件表第 2 行：沒有物件 @999' && !n.off), b.map((n) => n.name).join(' | '));
    await press(p, 'play');
    b = await buttons();
    check('told_pages: 問題: while playing nothing can be repaired', b.filter((n) => n.name.startsWith('刪除，')).length === 3 && b.filter((n) => n.name.startsWith('刪除，')).every((n) => n.off), JSON.stringify(b.filter((n) => n.name.startsWith('刪除'))));
    await press(p, 'check_heat');
    await p.step(60);
    await press(p, 'pause');
    await tap(p, `all('.row > button')[0]`);
    b = (await buttons()).filter((n) => /接觸/.test(n.name));
    check('told_pages: 效能: each group, its contacts and ms, and which is selected', b.length === 5 && b.every((n) => /^\S+ \d+( \+\d+)? 接觸 \d+　[\d.]+ ms$/.test(n.name)) && b.map((n) => n.on).join() === 'true,false,false,false,false', JSON.stringify(b));
    done('told_pages', p);
    p = await open('none');
    await share(p);
    for (const l of MINE.three) await run(p, l);
    await pick(p, 'three');
    await tap(p, `all('.row > :first-child')[1]`);
    b = await buttons();
    check('told_pages: 合併: each conflict and whose rows it takes', ['物件 396，目前', '物件 397，草稿', '全用目前', '全用草稿', '套用'].every((n) => b.some((m) => m.name === n)), b.map((n) => n.name).join(' | '));
    const page = await tree();
    check('told_pages: the page and its title', page.some((n) => n.role === 'tabpanel' && n.name === '合併') && page.some((n) => n.role === 'heading' && n.name === '合併 · three.ludraft'), page.filter((n) => /tabpanel|heading/.test(n.role)).map((n) => n.name).join());
    done('told_pages in a merge', p);
  }

  /** Every page, in the states that the pictures of the drawn ones were taken in. */
  async function tour(p, look) {
    await press(p, 'filter'); await look('filter');
    for (const id of ['lock static', 'lock box', 'hide sphere']) await press(p, id);
    await look('filter_on');
    for (const id of ['lock static', 'lock box', 'hide sphere']) await press(p, id);
    await press(p, 'checks'); await look('checks');
    await p.js(`${LIST}.scrollTop = 1e9`); await look('checks_end');
    await menu(p, '說明'); await look('help');
    await p.js(`${LIST}.scrollTop = 1e9`); await look('help_end');
    for (const name of ['one', 'three', 'many']) { await pick(p, name, { of: 'bad' }); await look(`merge_${name}`); }
    await press(p, 'merge_theirs'); await p.js(`${LIST}.scrollTop = 1e9`); await look('merge_end');
    await press(p, 'checks'); await press(p, 'check_heat'); await look('heat_none');
    await press(p, 'play'); await p.step(60); await press(p, 'pause'); await look('heat');
    await tap(p, `all('.row > button')[0]`); await p.js(`${LIST}.scrollTop = 1e9`); await look('heat_end');
    await press(p, 'stop');
    await press(p, 'close');
  }
  async function side_windows() {
    const files = { 'hall.scene': await scene('bad') };
    await eachWindow('side_windows', async (q, label, w, h) => {
      const p = { ...q, tapAt: q.tapAt ?? q.tap }, wrong = [];
      if (!(await p.js('!!window.showOpenFilePicker?.toString().includes("__open")'))) { // the first window of this page
        await p.js(PICKERS);
        await share(p);
        for (const l of [...MINE.three, ...MINE.many]) await run(p, l);
      }
      let n = 0;
      await tour(p, async (name) => {
        await p.step(3); n++;
        for (const t of [...await p.js(FITS), ...await p.js(SHOWS)]) wrong.push(`${name}: ${t}`);
        if (outDir && w === 844) await p.shot(`${outDir}/side_${label}${w}x${h}_${name}.png`);
      });
      check(`side_windows: ${label}${w} x ${h}, the pages in ${n} states`, wrong.length === 0, [...new Set(wrong)].slice(0, 6).join('; '));
    }, { files });
  }
  return { pages, many, rests, heat, told_pages, side_windows };
}
