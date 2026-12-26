// The parts of editor_panel_check.mjs for the menus and the timeline (editor/web/menu.mjs, time.mjs), each in its own Chrome:
//   menus       every step of tests/data/editor_menus_taps.txt, recorded when the module still drew them, changes the same
//   held_menus   what else can happen while a finger is on an item or on the timeline: nothing is pressed by mistake, play goes on
//   menu_windows each menu and the timeline in every window of the part `sizes`: at least 48 dp, in the window, nothing cut or covered
//   full_menus   60 bodies at one place, 200 changed values and 64 errors on the timeline: all can be reached, at most 0.5 ms per frame
//   told_menus   what a screen reader is told; a mouse; Escape
import { readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';

// What is wrong with the open menu, or with the timeline when none is open: a list of messages
const FITS = `(() => {
  const root = [...document.querySelectorAll('.menu, .time')].filter((e) => e.getClientRects().length).at(-1), out = [];
  if (!root) return ['nothing is up'];
  const dp = parseFloat(getComputedStyle(root).getPropertyValue('--dp')), box = (e) => e.getBoundingClientRect(), all = box(root), list = root.querySelector('.list');
  const name = (e) => (e.innerText || e.className).trim();
  if (all.left < SAFE[0] - 0.5 || all.top < SAFE[1] - 0.5 || all.right > innerWidth - SAFE[2] + 0.5 || all.bottom > innerHeight - SAFE[3] + 0.5) out.push('it leaves the window: ' + [all.left, all.top, all.right, all.bottom].map(Math.round));
  if (list && list.scrollWidth > list.clientWidth) out.push('it is wider than its box');
  const items = [...root.querySelectorAll('button, .track')].filter((e) => e.getClientRects().length);
  const meet = (a, b) => Math.min(a.right, b.right) - Math.max(a.left, b.left) > 0.5 && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > 0.5;
  for (const e of items) {
    e.scrollIntoView({ block: 'nearest' });
    const r = box(e), high = e.matches('.track') ? all.height : r.height, wide = r.width + (e.matches('.track') ? 30 * dp : 0); // a finger has 12 and 18 dp beyond its ends
    if (wide < 48 * dp - 0.5 || high < 48 * dp - 0.5) out.push(name(e) + ' is ' + Math.round(r.width / dp) + ' x ' + Math.round(high / dp) + ' dp');
    if (r.left < all.left - 0.5 || r.right > all.right + 0.5 || r.top < all.top - 0.5 || r.bottom > all.bottom + 0.5) out.push(name(e) + ' leaves it');
    for (const [x, y] of [[0.5, 0.5], [0.05, 0.1], [0.95, 0.9]]) { const on = document.elementFromPoint(r.left + r.width * x, r.top + r.height * y); if (!(e.disabled ? root.contains(on) : on?.closest('button, .track') === e)) out.push(name(e) + ' is covered'); }
    for (const o of items) if (o !== e && meet(box(e), box(o))) out.push(name(e) + ' lies on ' + name(o));
  }
  if (root.matches('.time') && box(root.querySelector('.track')).width < 24 * dp) out.push('the track is ' + Math.round(box(root.querySelector('.track')).width / dp) + ' dp long');
  const panel = document.querySelector('.page:not([hidden])');
  if (root.matches('.time') && panel?.getClientRects().length && meet(all, box(panel))) out.push('it lies on the panel');
  for (const other of document.querySelectorAll('.buttons button')) if (root.matches('.time') && other.getClientRects().length && meet(all, box(other))) out.push('it lies on ' + (other.ariaLabel ?? other.innerText));
  const words = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let t = words.nextNode(); t; t = words.nextNode()) {
    const e = t.parentElement, range = document.createRange();
    if (!t.data.trim() || !e.getClientRects().length) continue;
    range.selectNodeContents(t);
    const r = box(range), b = box(e.closest('span, h2, h3, .now, .watch')), size = parseFloat(getComputedStyle(e).fontSize) / dp;
    if (!e.matches('h2, .watch') && (r.left < b.left - 0.5 || r.right > b.right + 0.5)) out.push('cut: ' + t.data);
    if (size < 10) out.push(t.data + ' is written in ' + size.toFixed(1) + ' dp');
    if (!e.matches('.watch') && /[。，？！]|[\\u4e00-\\u9fff]{7}/.test(t.data)) out.push('a sentence: ' + t.data);
  }
  for (const e of [root, ...root.querySelectorAll('*')]) { const c = getComputedStyle(e).borderRadius; if (e.getClientRects().length && c !== (e.matches('.menu, .time, .time button') ? 4 * dp + 'px' : e.matches('.knob') ? '50%' : '0px')) out.push('a corner of ' + c + ' on ' + (e.className || e.tagName)); }
  return [...new Set(out)];
})()`;

/** `check`, `done`, `cost`, `eachWindow` are editor_panel_check.mjs's own. `record`: gets each step with what it changed instead (a new file). */
export function menuParts({ base, root, outDir, check, done, cost, eachWindow, record = null }) {
  const PICKERS = `(() => { window.__saved = null; window.__open = null;
    window.showSaveFilePicker = async ({ suggestedName }) => ({ name: suggestedName, createWritable: async () => { const parts = []; return { write: async (b) => { parts.push(b); }, close: async () => { window.__saved = [...new Uint8Array(await new Blob(parts).arrayBuffer())]; } }; } });
    window.showOpenFilePicker = async () => { if (!window.__open) throw new DOMException('no', 'AbortError'); const f = new File([new Uint8Array(window.__open)], 'play.ludensbug'); return [{ name: f.name, getFile: async () => f }]; }; })()`;
  const open = async (more = {}) => {
    const p = await openPage({ chrome: process.argv[2], url: `${base}/index.html?offscreen&manual&nomusic&scenefile=hall.scene`, density: 2, draw: false, ...more });
    await p.js(PICKERS);
    for (let i = 0; i < 100 && (await p.state()).bodies.length < 400; i++) { await p.step(); await p.sleep(50); }
    await p.step(5);
    return p;
  };
  const middle = (p, q) => p.js(`(() => { const e = ${q}; if (!e || !e.getClientRects().length) return null; e.scrollIntoView({ block: 'nearest' }); const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
  const item = (name) => `[...document.querySelectorAll('.menu button')].find((b) => b.textContent.startsWith(${JSON.stringify(name)}))`;
  const bar = (id) => `document.querySelector('.buttons [data-id="${id}"]')`;
  const track = (p) => p.js(`(() => { const r = document.querySelector('.time .track').getBoundingClientRect(); return [r.x, r.y + r.height / 2, r.width]; })()`);
  const lines = (s) => s.journal.filter((l) => !/^tick /.test(l));

  const values = (s) => ({ playing: s.playing, undo: s.can_undo, redo: s.can_redo, sel: s.selection.slice(0, 3).join(' '), n: s.bodies.length, frame: s.play_frame,
    ...Object.fromEntries(['panel', 'pop', 'frozen', 'replaying', 'mark_at', 'clipboard', 'mirror', 'strip_hidden', 'filter_open', 'help_open', 'graph_open', 'sheet_open', 'sheet_doc', 'table_open', 'open_id'].map((k) => [k, s.ui[k]])) });
  const changes = (a, b) => {
    const was = values(a), is = values(b), out = Object.keys(is).filter((k) => was[k] !== is[k] && !(k === 'frame' && !b.playing)).map((k) => `${k} ${is[k]}`);
    out.push(...lines(b).slice(lines(a).length).map((l) => `"${l}"`));
    if (JSON.stringify(a.ui.clicks) !== JSON.stringify(b.ui.clicks)) out.push(`(${b.ui.clicks.at(-1)})`);
    if (a.hash !== b.hash) out.push(`#${b.hash.slice(-6)}`);
    if (JSON.stringify(a.messages) !== JSON.stringify(b.messages)) out.push(`SAID ${b.messages.at(-1)}`);
    return out.join(', ');
  };
  async function menus() {
    const flows = [];
    for (const row of readFileSync(new URL('tests/data/editor_menus_taps.txt', root), 'utf8').split('\n')) {
      if (!row || row[0] === '#') { if (flows.length) flows.at(-1).push(row); } else if (row === 'open') flows.push([]); else flows.at(-1).push(row);
    }
    await Promise.all(flows.map(async (steps, flow) => {
      const p = await open();
      let was = await p.state(), bad = 0, n = 0;
      for (const row of steps) {
        if (!row || row[0] === '#') { record?.(flow, row); continue; }
        n++;
        const cut = row.search(/ =( |$)/), step = cut < 0 ? row : row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' ');
        let at = null, found = true;
        if (verb === 'tap') at = rest.map(Number);
        else if (verb === 'long') { await p.touch('touchStart', [rest.map(Number)]); await p.step(); await p.step(45); await p.touch('touchEnd', []); await p.step(3); }
        else if (verb === 'bar') at = await middle(p, bar(what));
        else if (verb === 'item') { at = await middle(p, item(what)); found = !!at; }
        else if (verb === 'hit') at = await middle(p, `document.querySelectorAll('.menu button')[${what}]`);
        else if (verb === 'next') at = await middle(p, `document.querySelector('.time button')`);
        else if (verb === 'at') { const [x, y, w] = await track(p); at = [x + w * what, y]; }
        else if (verb === 'scrub') { const [x, y, w] = await track(p), [a, b] = rest.map(Number); await p.drag([x + w * a, y], [x + w * b, y], 10); }
        else if (verb === 'wait') await p.step(Number(what));
        else if (verb === 'key') { for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, code: what, key: what }); await p.step(1); } }
        else if (verb === 'save' || verb === 'load') { // an item that opens a window of the browser's, and what comes of it, which takes a frame or two
          await p.tap(...await middle(p, item(what)));
          for (let i = 0; i < 200 && !(verb === 'save' ? await p.js('!!window.__saved') : (await p.state()).ui.replaying); i++) { await p.sleep(20); if (verb === 'load') await p.step(1); }
        }
        else if (verb === 'answer') await p.js('window.__open = window.__saved; 0');
        else if (verb === '>') await p.js(`(() => { try { game.console(${JSON.stringify(what)}); } catch (e) {} })()`);
        if (at) await p.tap(...at);
        await p.step(3);
        const is = await p.state(), got = changes(was, is);
        was = is;
        if (record) record(flow, `${step} = ${found ? got : 'NO SUCH ITEM'}`);
        else if (got !== want || (!found && want)) { check(`menus: step ${n} of flow ${flow + 1} \`${step}\``, false, `${found ? got : 'no such item'}, not ${want}`); if (++bad > 3) break; }
      }
      if (!record) check(`menus: ${n} steps change what they changed when the module drew the menus and the timeline`, bad === 0, was.hash);
      done('menus', p);
    }));
  }
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const run = async (p, line) => { await p.js(`(() => { try { game.console(${JSON.stringify(line)}); } catch (e) {} })()`); await p.step(2); };
  const long = async (p, x, y) => { await p.touch('touchStart', [[x, y, 9]]); await p.step(45); await p.touch('touchEnd', []); await p.step(4); };
  const key = async (p, code) => { for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, code, key: code }); await p.step(2); } };
  const BODY = [378, 262];

  async function held_menus() {
    const p = await open(), all = async () => { const s = await p.state(); return JSON.stringify([s.hash, lines(s), s.ui.clicks, s.playing, s.selection, s.ui.panel]); };
    const down = async (at, finger = 1) => { await p.touch('touchStart', [[...at, finger]]); await p.step(2); }, up = async () => { await p.touch('touchEnd', []); await p.step(4); };
    const wrong = [], still = async (name) => { const was = await all(); await up(); const is = await all(); if (is !== was) wrong.push(`${name}: ${is.slice(-160)}`); if ((await p.state()).ui.pop) await press(p, 'more'); };
    await long(p, ...BODY); await down(await p.item('刪除')); await key(p, 'Escape'); await still('Escape under the finger');
    await long(p, ...BODY); await down(await p.item('刪除')); await run(p, 'delete_body 396'); await still('the body is gone');
    await run(p, 'undo');
    await press(p, 'more'); await down(await p.item('說明')); await press(p, 'more'); await press(p, 'more'); await still('the menu was closed and opened again');
    await press(p, 'more'); await down(await p.item('匯出草稿')); await press(p, 'more'); await long(p, 150, 200); await still('another menu is open');
    await press(p, 'more');
    const from = await p.item('說明'), to = await p.item('工具列放右邊');
    await p.touch('touchStart', [[...from, 1]]); await p.touch('touchMove', [[...to, 1]]); await p.step(2); await still('the finger slid to another item');
    check('held_menus: a finger whose menu closed or changed, or that left the item, presses nothing', wrong.length === 0, wrong.join('; '));
    await press(p, 'more');
    const one = await p.item('說明'), two = await p.item('事件表');
    await p.touch('touchStart', [[...one, 1], [...two, 2]]); await p.step(2);
    await p.touch('touchEnd', [[...one, 1]]); await p.step(4); await up();
    let s = await p.state();
    check('held_menus: of two fingers on two items the first to lift counts', s.ui.pop === 0 && +!!s.ui.help_open + +!!s.ui.sheet_open === 1, `help ${s.ui.help_open}, sheet ${s.ui.sheet_open}`);
    await press(p, 'close');
    const beside = [];
    for (const [name, at] of [['the scene', [150, 330]], ['a button of the tools', await middle(p, bar('select'))], ['the top row', await middle(p, bar('filter'))], ['a button of the menu that is off', null]]) {
      await press(p, 'more');
      const was = await p.state();
      await p.tap(...at ?? await p.item('匯出 bug 回報')); await p.step(3);
      const is = await p.state();
      if (is.ui.pop !== (at ? 0 : was.ui.pop) || is.hash !== was.hash || is.ui.filter_open) beside.push(`${name}: menu ${is.ui.pop}`);
      if (is.ui.pop) await press(p, 'more');
    }
    check('held_menus: a tap beside the menu closes it and presses no button; one on an item that is off does nothing', beside.length === 0, beside.join('; '));
    // the timeline
    await press(p, 'play'); await p.step(200);
    const [x, y, w] = await track(p), count = async () => lines(await p.state()).filter((l) => l.startsWith('seek ')).length, seeks = await count(), ends = [];
    for (const [a, b] of [[0.9, 0.2], [0.3, 0.7], [0.5, -3], [0.5, 3], [0.1, 0.1]]) { await p.drag([x + w * a, y], [Math.min(Math.max(x + w * b, 1), 843), y - 60], 6); ends.push((await count()) - seeks); }
    check('held_menus: one drag on the timeline is one line of the journal, also one that leaves it', `${ends}` === '1,2,3,4,5', String(ends));
    const goes = async () => { const a = (await p.state()).play_frame; await p.step(20); return (await p.state()).play_frame > a; };
    const over = [];
    const grab = async () => { await p.touch('touchStart', [[x + w * 0.5, y, 1]]); await p.step(3); if (await goes()) over.push('play does not hold under the finger'); };
    await grab(); await press(p, 'pause'); await up(); if (!(await p.state()).ui.frozen || await goes()) over.push('paused meanwhile: it runs on'); await press(p, 'resume'); if (!(await goes())) over.push('暫停 again: it stands');
    await grab(); await p.resize(390, 844); await p.js(`dispatchEvent(new Event('resize'))`); await p.sleep(60); await p.step(3); await p.resize(844, 390); await p.js(`dispatchEvent(new Event('resize'))`); await p.sleep(60); await p.step(3);
    if (!(await goes())) over.push('turned to portrait and back: it stands');
    await up(); if (!(await goes())) over.push('turned and lifted: it stands');
    await grab(); await press(p, 'more'); await up(); await press(p, 'more'); if (!(await goes())) over.push('a menu came over it: it stands');
    await grab(); await p.touch('touchStart', [[x + w * 0.5, y, 1], [x + w * 0.9, y, 2]]); await p.step(2); const mine = (await p.state()).play_frame; await p.touch('touchEnd', [[x + w * 0.9, y, 2]]); await p.step(2);
    if ((await p.state()).play_frame !== mine) over.push('a second finger moves it'); await up(); if (!(await goes())) over.push('two fingers: it stands');
    await grab(); await press(p, 'stop'); await up(); s = await p.state(); if (s.playing) over.push('停止 under the finger: it plays'); if (s.ui.pop) await press(p, 'menu_drop');
    await press(p, 'play'); if (!(await goes())) over.push('the next play stands'); await press(p, 'stop');
    check('held_menus: whatever happens under a finger on the timeline, play goes on afterwards', over.length === 0, over.join('; '));
    done('held_menus', p);
  }

  const stack = async (n) => { // the hall with `n` boxes at one place, 5 m up
    const text = await (await fetch(`${base}/hall.scene`)).text(), from = +text.match(/^bodies\.count = (\d+)/m)[1], one = text.split('\n').filter((l) => l.startsWith('body.396.'));
    const row = (i) => one.map((l) => l.replace('body.396.', `body.${from + i}.`).replace(/(\.pos\.x) = .*/, '$1 = 2.0').replace(/(\.pos\.y) = .*/, '$1 = 5.0').replace(/(\.pos\.z) = .*/, '$1 = 6.0').replace(/(\.static) = .*/, '$1 = true')).join('\n');
    return text.replace(/^bodies\.count = .*/m, `bodies.count = ${from + n}`).replace(/\n(?=body\.1\.)/, '\n') + Array.from({ length: n }, (_, i) => row(i)).join('\n') + '\n';
  };
  /** Opens 同位置物件 where the most bodies are; gives how many it has. */
  const hits = async (p) => {
    for (let y = 100; y < 240; y += 14) for (let x = 100; x < 760; x += 30) {
      await long(p, x, y);
      if (await p.item('同位置物件')) { const n = +(await p.js(`[...document.querySelectorAll('.menu button')].find((b) => b.textContent.startsWith('同位置')).textContent.match(/\\d+/)[0]`)); if (n >= 60) { await press(p, 'menu_hits'); return n; } }
      if ((await p.state()).ui.pop) await key(p, 'Escape');
    }
    return 0;
  };

  async function menu_windows() {
    await eachWindow('menu_windows', async (p, label, w, h, safe) => {
      const wrong = [], fits = FITS.replaceAll('SAFE', JSON.stringify(safe));
      const look = async (name) => { for (const t of await p.js(fits)) wrong.push(`${name}: ${t}`); if (outDir && w === 844) await p.shot(`${outDir}/menu_${label.replace(/\W+/g, '_')}${name}.png`); };
      await p.js(PICKERS);
      await press(p, 'more'); await look('more');
      await p.fit(w > 700 ? 568 : 844, 320); if ((await p.state()).ui.pop) await look('more, in a window of another size'); await p.fit(w, h);
      if ((await p.state()).ui.pop) await press(p, 'more');
      if ((await p.state()).ui.panel) await press(p, 'close');
      const mid = [w / 2 + (BODY[0] - 422) * h / 390, h / 2 + (BODY[1] - 195) * h / 390];
      for (const [name, at] of [['a body', mid], ['the edge', [w - safe[2] - 90, h - safe[3] - 30]], ['the scene', [w / 2 - 150 * h / 390, h * 0.3]]]) {
        await long(p, ...at);
        if ((await p.state()).ui.pop) await look(name); else if (name === 'a body') wrong.push('no menu on the body');
        if (name === 'a body' && await p.item('同位置')) { await press(p, 'menu_hits'); await look('bodies at one place'); }
        if ((await p.state()).ui.pop) await key(p, 'Escape');
      }
      await run(p, 'select 396'); await press(p, 'play'); await p.step(30); await look('playing');
      await run(p, 'nudge_body x 0.50'); await press(p, 'more'); await press(p, 'menu_save_report'); for (let i = 0; i < 50 && !await p.js('!!window.__saved'); i++) { await p.sleep(20); await p.step(); } await press(p, 'stop'); if ((await p.state()).ui.pop) { await look('保留'); await press(p, 'menu_drop'); } else wrong.push('no 保留');
      await p.js('window.__open = window.__saved; 0'); await press(p, 'more'); await press(p, 'menu_open_report');
      for (let i = 0; i < 50 && !(await p.state()).playing; i++) { await p.sleep(20); await p.step(2); }
      if (!(await p.state()).ui.panel || !await p.js(`!!document.querySelector('.time button')?.getClientRects().length`)) wrong.push('no report beside the panel'); else await look('a report beside the panel');
      await press(p, 'stop'); if ((await p.state()).ui.pop) await press(p, 'menu_drop');
      check(`menu_windows: ${label}${w} x ${h}`, wrong.length === 0, [...new Set(wrong)].slice(0, 6).join('; '));
    });
  }

  async function full_menus() {
    const p = await open({ files: { 'hall.scene': await stack(60) } }), n = await hits(p);
    const got = await p.js(`(() => { const l = document.querySelector('.menu .list'), all = [...l.querySelectorAll('button')], free = all.filter((b) => { b.scrollIntoView({ block: 'nearest' }); const r = b.getBoundingClientRect(); return document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)?.closest('button') === b; }); return [all.length, free.length, new Set(all.map((b) => b.dataset.id)).size, all.at(-1).dataset.id]; })()`);
    check('full_menus: 60 bodies and more at one place: each has a row that can be reached', n >= 60 && got[0] === n && got[1] === n && got[2] === n, `${n}: ${got}`);
    if (outDir) await p.shot(`${outDir}/menu_60.png`);
    const box = await p.js(`(() => { const l = document.querySelector('.menu .list'), r = l.getBoundingClientRect(); l.scrollTop = 0; return [r.x + r.width / 2, r.y + r.height - 30, l.scrollHeight]; })()`), was = await p.state();
    // a tap on a list that still glides stops it and chooses nothing: wait until it lies still for longer than the page asks for, however slow the machine
    await p.js(`(() => { const l = document.querySelector('.menu .list'); window.last = ['scrollend', performance.now()]; for (const type of ['scroll', 'scrollend']) l.addEventListener(type, () => { window.last = [type, performance.now()]; }); return 0; })()`);
    const lies = async () => { for (let i = 0; i < 200 && !await p.js(`window.last[0] === 'scrollend' && performance.now() - window.last[1] > 600`); i++) await p.sleep(50); };
    await p.drag([box[0], box[1]], [box[0], box[1] - 200], 8);
    const s1 = await p.state(), top = await p.js(`document.querySelector('.menu .list').scrollTop`);
    check('full_menus: a finger that drags over the rows scrolls them and chooses none', top > 120 && s1.ui.pop === was.ui.pop && `${s1.selection}` === `${was.selection}`, `${top} px, menu ${s1.ui.pop}`);
    await lies();
    const last = await middle(p, `[...document.querySelectorAll('.menu button')].at(-1)`);
    await p.sleep(100); await lies(); // bringing it into view scrolled too
    await p.tap(...last); await p.step(3);
    const s2 = await p.state();
    check('full_menus: a tap on the last row selects that body', `hit_${s2.selection}` === got[3] && s2.ui.pop === 0, `${s2.selection}, ${got[3]}`);
    await hits(p);
    const open_ms = await cost(p, 'game.step(1, false);', 0.5);
    check('full_menus: the menu of 60 costs nothing while it stays: at most 0.5 ms per frame', open_ms <= 0.5, open_ms.toFixed(3));
    if ((await p.state()).ui.pop) await key(p, 'Escape');
    // the timeline with as many marks as it gets
    await run(p, 'select 396'); await press(p, 'play');
    for (let i = 0; i < 200; i++) { await p.js(`(() => { try { game.console('nudge_body x ${i % 2 ? '-' : ''}0.50'); } catch (e) {} game.step(2, false); })()`); }
    await p.js(`(() => { const read = game.pagePanel; game.pagePanel = () => { const s = JSON.parse(read()); if (s.panel?.time) { s.panel.time.errors = Array.from({ length: 64 }, (_, i) => [6 * i, i % 9 ? 0 : 1]); s.panel.time.next = [1, 64]; } return JSON.stringify(s); }; })()`);
    await p.step(2);
    const marks = await p.js(`[...document.querySelectorAll('.time path')].map((e) => (e.getAttribute('d').match(/M/g) ?? []).length)`);
    check('full_menus: 200 changed values and 64 errors are all marked', marks[1] >= 200 && marks[2] + marks[3] === 64, String(marks));
    if (outDir) await p.shot(`${outDir}/time_full.png`);
    await p.js('delete window.none; 0');
    const ms = await cost(p, 'window.shell.panel.poll(); ', 0.5);
    check('full_menus: with those marks at most 0.5 ms per frame', ms <= 0.5, ms.toFixed(3));
    done('full_menus', p);
  }

  async function told_menus() {
    const p = await open({ mouse: true }), tree = async () => (await p.send('Accessibility.getFullAXTree')).nodes.filter((n) => !n.ignored).map((n) => ({ role: n.role?.value, name: n.name?.value ?? '', off: !!n.properties?.find((q) => q.name === 'disabled')?.value.value, says: n.value?.value ?? n.properties?.find((q) => q.name === 'valuetext')?.value.value }));
    await press(p, 'more');
    let t = await tree();
    const menu = t.find((n) => n.role === 'menu'), items = t.filter((n) => n.role === 'menuitem');
    check('told_menus: 更多 is a menu with 12 items in 3 named groups, the one that is off said so', menu?.name === '更多' && items.length === 12 && items.find((n) => n.name === '匯出 bug 回報')?.off && !items.find((n) => n.name === '說明')?.off && ['編輯器', '檔案', '畫面'].every((g) => t.some((n) => n.role === 'group' && n.name === g)), JSON.stringify(items.slice(0, 3)));
    const click = async (at) => { await p.point('mouseMoved', ...at); await p.step(); await p.point('mousePressed', ...at); await p.step(); await p.point('mouseReleased', ...at); await p.step(4); };
    const shade = (name) => p.js(`getComputedStyle([...document.querySelectorAll('.menu button')].find((b) => b.textContent === '${name}')).backgroundImage`);
    await p.point('mouseMoved', ...await p.item('說明'));
    const [lit, off] = [await shade('說明'), await shade('事件表')];
    check('told_menus: the item under the mouse is lit', lit !== off, `${lit}, ${off}`);
    await click(await p.item('說明'));
    let s = await p.state();
    check('told_menus: a click of the mouse on an item counts', s.ui.help_open && s.ui.pop === 0, `help ${s.ui.help_open}, menu ${s.ui.pop}`);
    await press(p, 'close'); await press(p, 'more'); await key(p, 'Escape');
    check('told_menus: Escape closes the menu', (await p.state()).ui.pop === 0 && !(await p.item('說明')));
    await press(p, 'play'); await p.step(120);
    t = await tree();
    const slider = t.find((n) => n.role === 'slider');
    check('told_menus: the timeline is a slider that says its frame', slider?.name === '時間軸' && /^第 \d+ 幀$/.test(await p.js(`document.querySelector('.track').getAttribute('aria-valuetext')`)), JSON.stringify(slider));
    await press(p, 'pause');
    const frames = [];
    await p.js(`document.querySelector('.track').focus()`);
    for (const code of ['Home', 'ArrowRight', 'ArrowRight', 'ArrowLeft', 'End']) { await key(p, code); await p.step(2); frames.push((await p.state()).play_frame); }
    const all = (await p.state()).play_len, sought = lines(await p.state()).filter((l) => l.startsWith('seek ')).length;
    check('told_menus: the keys move the timeline', `${frames}` === `0,1,2,1,${all}`, `${frames} of ${all}`);
    await press(p, 'resume');
    const [x, y, w] = await track(p), len = (await p.state()).play_frame;
    await p.point('mouseMoved', x + w * 0.8, y); await p.point('mousePressed', x + w * 0.8, y); await p.step(2);
    await p.point('mouseMoved', x + w * 0.5, y); await p.step(2); await p.point('mouseMoved', x + w * 0.25, y); await p.step(2);
    s = await p.state();
    const at = s.play_frame;
    await p.point('mouseReleased', x + w * 0.25, y); await p.step(2);
    check('told_menus: the mouse drags the timeline', Math.abs(at - len * 0.25) < len * 0.06 && lines(await p.state()).filter((l) => l.startsWith('seek ')).length === sought + 1, `frame ${at} of ${len}`);
    done('told_menus', p);
  }
  return { menus, held_menus, menu_windows, full_menus, told_menus };
}
