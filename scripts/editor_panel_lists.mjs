// Parts of scripts/editor_panel_check.mjs: the 物件 and 素材 tabs and one asset's page (editor/web/lists.mjs, rows.mjs, asset.mjs).
//   lists   every step of tests/data/editor_lists_taps.txt, recorded when the module still drew them, changes the same
//   rows    10,007 bodies and 302 assets: at most 60 rows on the page, no empty one in view after a jump or during a flick; a list
//           stays where it was while another page is up; ms per frame
//   typing  the search field: its keys do not reach the module, an input method's half characters look for nothing, what ends it
//   held    fingers on rows: a scroll, a stop, a row that goes away or moves under one, one more finger on the scene; the mouse
//   told    what a screen reader is told about the lists
//   fits    both in every window of the part `sizes`: each control is at least 48 dp, on the page and on no other; no text is cut but
//           a long name, which ends in …; every message is there; corners, colours and texts follow the module's rules
import { readFileSync } from 'node:fs';

const BIG = [10007, 302];
const ROW = 56, HEAD = 32, SEARCH = 56; // dp (editor/web/rows.mjs)

/** The scene file `hall` over and over, 60 m apart, up to `BIG` bodies, with assets that are not loaded. */
function bigScene(hall) {
  const [count, assets] = BIG, bodies = [], other = [];
  for (const row of hall.trimEnd().split('\n')) {
    const m = /^body\.(\d+)\.(.*)$/.exec(row);
    if (m) (bodies[m[1]] ??= []).push(m[2]); else other.push(row);
  }
  const out = other.map((row) => {
    if (row.startsWith('bodies.count')) return `bodies.count = ${count}`;
    const m = /^(draw_material\.\S+\.bodies = )(.*)$/.exec(row);
    if (!m) return row;
    const ids = m[2].split(' ').map(Number), all = [];
    for (let at = 0; at < count; at += bodies.length) all.push(...ids.map((i) => i + at).filter((i) => i < count));
    return m[1] + all.join(' ');
  });
  const rows = [];
  for (let i = 0; i < count; i++) {
    const copy = Math.floor(i / bodies.length);
    for (const row of bodies[i % bodies.length]) {
      const m = copy ? /^pos\.([xz]) = (.*)$/.exec(row) : null;
      rows.push(`body.${i}.${m ? `pos.${m[1]} = ${Number(m[2]) + 60 * (m[1] === 'x' ? copy % 5 : Math.floor(copy / 5))}` : row}`);
    }
  }
  const cut = out.findIndex((row) => row.startsWith('draw_material.')), files = [];
  const kinds = ['glb', 'glb', 'wav', 'mp3', 'vdb', 'abc', 'glb', 'flac'];
  for (let i = 0; i < assets; i++) files.push(`asset.prop_${i} = assets/prop_${i}.${kinds[i % kinds.length]}`);
  return [out.slice(0, cut), rows, out.slice(cut), files].flat().join('\n') + '\n';
}

// What is wrong with the page of the panel that is up, as it stands: a list of messages
/** Script: from now on `window.still` says whether `list` was at rest when the last finger touched the screen, whenever the page heard of it. */
export const TOUCHED = (list) => `(() => { let rested = 0, goes = false;
  ${list}.addEventListener('scroll', () => { goes = true; });
  ${list}.addEventListener('scrollend', () => { goes = false; rested = performance.now(); });
  addEventListener('pointerdown', (e) => { window.still = !goes && e.timeStamp > rested; }, true); })()`;

/** Page script: which paths of `paths` (selectors) run under a card (`cards`, a selector) that they do not join: a list. */
export const UNDER = (paths, cards) => `(() => {
  const seen = (e) => e.getClientRects().length > 0, boxes = [...document.querySelectorAll('${cards}')].filter(seen).map((e) => e.getBoundingClientRect()), out = [];
  for (const path of [...document.querySelectorAll('${paths}')].filter(seen)) for (const d of (path.getAttribute('d') ?? '').split(/(?=M)/).filter(Boolean)) {
    const one = document.createElementNS('http://www.w3.org/2000/svg', 'path'), m = path.getScreenCTM();
    one.setAttribute('d', d);
    const all = one.getTotalLength(), spots = Array.from({ length: 101 }, (_, i) => { const p = one.getPointAtLength(all * i / 100); return [p.x * m.a + m.e, p.y * m.d + m.f]; });
    const hit = boxes.map((r, i) => (spots.some(([x, y]) => x > r.left + 1 && x < r.right - 1 && y > r.top + 1 && y < r.bottom - 1) ? i : -1)).filter((i) => i >= 0);
    const ends = [spots[0], spots[100]].map(([x, y]) => boxes.findIndex((r) => x > r.left - 9 && x < r.right + 9 && y > r.top - 1 && y < r.bottom + 1));
    if (all > 40 && hit.some((i) => !ends.includes(i))) out.push(d.slice(0, 60) + ' under card ' + hit);
  }
  return out;
})()`;

export const FITS = `(() => {
  const seen = (e) => e.getClientRects().length > 0 && e.checkVisibility({ visibilityProperty: true }), box = (e) => e.getBoundingClientRect(), out = [], root = [...document.querySelectorAll('.page')].find(seen);
  if (!root) return ['no page is up'];
  const dp = parseFloat(getComputedStyle(root).getPropertyValue('--dp')), all = box(root), list = [...root.querySelectorAll('.list')].find(seen) ?? root.querySelector('.list'), view = list && seen(list) ? box(list) : null;
  const name = (e) => (e.getAttribute('aria-label') || e.innerText || e.className).trim().replace(/\\s+/g, ' ').slice(0, 40), at = (e) => document.elementFromPoint(box(e).left + box(e).width / 2, box(e).top + box(e).height / 2);
  const listed = (e) => !!list && list.contains(e);
  const free = (e, r) => { // is it all its own? A point every 10 px, as far as the list shows it
    const end = Math.min(r.bottom, innerHeight, listed(e) ? view.bottom : 1e9);
    for (let y = Math.max(r.top, listed(e) ? view.top : 0) + 5; y < end - 1; y += 10) for (let x = r.left + 5; x < r.right - 1; x += 10) if (!e.contains(document.elementFromPoint(x, y))) return false;
    return true;
  };
  const meet = (a, b) => Math.min(a.right, b.right) - Math.max(a.left, b.left) > 0.5 && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > 0.5;
  if (all.left < -0.5 || all.top < -0.5 || all.right > innerWidth + 0.5 || all.bottom > innerHeight + 0.5) out.push('the page leaves the window');
  if (view && list.scrollWidth > list.clientWidth) out.push('the list is wider than the page');
  if (view && view.height < 1.5 * 56 * dp) out.push('the list is ' + Math.round(view.height / dp) + ' dp high');
  if (view && box(root.lastElementChild).bottom > all.bottom + 0.5) out.push('the page is higher than its room');
  const parts = [...root.querySelectorAll('button, input, .slide .track, .empty, .said, h2, h3, .views small, .own span, .lines div')].filter((e) => seen(e) && !e.matches('.plot button')).map((e) => ({ e, r: box(e), in: !!view && list.contains(e) }));
  parts.forEach(({ e, r, in: inside }, i) => {
    if (e.matches('button, input, .track') && !e.matches('.drops') && (r.width < 48 * dp - 0.5 || r.height < 48 * dp - 0.5)) out.push(name(e) + ' is ' + Math.round(r.width / dp) + ' x ' + Math.round(r.height / dp) + ' dp');
    if (r.left < all.left - 0.5 || r.right > all.right + 0.5 || (!inside && r.bottom > all.bottom + 0.5)) out.push(name(e) + ' leaves the page');
    if (!inside && view && meet(r, view)) out.push(name(e) + ' lies on the list');
    if (e.matches('button, input, .track') ? !e.disabled && !free(e, r) : !inside && !(at(e) && (e.contains(at(e)) || at(e).contains(e)))) out.push(name(e) + ' is covered');
    for (const o of parts.slice(i + 1)) if (o.in === inside && !o.e.contains(e) && !e.contains(o.e) && meet(r, o.r)) out.push(name(e) + ' lies on ' + name(o.e));
  });
  const words = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let t = words.nextNode(); t; t = words.nextNode()) {
    const e = t.parentElement, short = e.matches('.rows span, .rows small, .table .row > button, h2, .cell b, .board b, .board small, .title small'), range = document.createRange(); // \`short\`: a name that may end in …
    if (!t.data.trim() || !seen(e) || e.matches('.plot button *')) continue;
    range.selectNodeContents(t);
    const r = box(range), own = box(e), b = box(e.closest('button, .cell, .now, .views div, .said') ?? e), size = parseFloat(getComputedStyle(e).fontSize);
    const over = Math.max(r.height / Math.round(r.height / (1.45 * size)) - size, 0) / 2; // above and below the letters a font has more room
    if (r.left < b.left - 0.5 || (!short && r.right > Math.min(b.right, getComputedStyle(e).overflow === 'hidden' ? own.right : b.right) + 0.5) || r.top + over < b.top - 0.5 || r.bottom - over > b.bottom + 0.5) out.push('cut: ' + t.data);
    if (short && own.width < Math.min(r.width - 0.5, 4 * size)) out.push('only ' + Math.round(own.width / dp) + ' dp of ' + t.data);
    if (own.right > b.right + 0.5) out.push(t.data + ' runs out of its box');
    if (size < 10 * dp - 0.01) out.push(t.data + ' is written in ' + (size / dp).toFixed(1) + ' dp');
    if (!e.matches('.said b, .lines div, .own span, .sheet .row *, .check .row span, .plot small') && /[。，？！]|[\\u4e00-\\u9fff]{6}/.test(t.data)) out.push('a sentence: ' + t.data);
  }
  for (const e of root.querySelectorAll('*')) if (seen(e) && getComputedStyle(e).borderRadius !== (e.matches('.act, .board button') ? 4 * dp + 'px' : e.matches('.dot, .port, .knob, .plot button') ? '50%' : '0px')) out.push('a corner of ' + getComputedStyle(e).borderRadius + ' on ' + name(e));
  for (const b of [...root.querySelectorAll('.row > button')].filter(seen)) {
    if (b.parentNode.querySelectorAll(':scope > button').length === 1 && (Math.abs(box(b).left - view.left) > 0.5 || Math.abs(box(b).width - list.clientWidth) > 0.5)) out.push(name(b) + ' does not go from edge to edge');
    if ((getComputedStyle(b).backgroundColor === 'rgb(58, 61, 68)') !== (b.classList.contains('on') || b.parentNode.matches('.open:not(.lit)'))) out.push(name(b) + ' is ' + getComputedStyle(b).backgroundColor);
  }
  const values = root.querySelector('.grid'); // of an asset, when the list is at its top
  if (view && root.matches('.asset') && seen(values) && !list.scrollTop && view.height > 131 * dp && box(values).bottom > view.bottom + 0.5) out.push('the two values end ' + Math.round((box(values).bottom - view.bottom) / dp) + ' dp too low');
  return [...new Set(out)];
})()`;

// Where that page shows something else than the module says: a list of messages. An asset's 上視 is x to the right and z up, its
// 前視 x and y, neither stretched; what failed is red in the list and amber in the count above it.
const SHOWS = `(async () => {
  const page = JSON.parse(game.pagePanel()).panel.page, a = page.asset, root = document.querySelector('.' + page.is), out = [];
  const { ICONS } = await import(new URL('icons.mjs', location.href)), colour = (e) => getComputedStyle(e).color, text = (s) => [...root.querySelectorAll(s)].map((e) => e.textContent).join('|');
  const same = (what, is, want) => { if (is !== want) out.push(what + ' is ' + is + ', not ' + want); };
  const icon = (name) => { const e = document.createElement('i'); e.innerHTML = '<svg>' + ICONS[name] + '</svg>'; return e.innerHTML.slice(5, -6); };
  const rows = [...root.querySelectorAll('.row > button:last-child')], notes = { entities: 'rgb(184, 187, 193)', assets: 'rgb(255, 122, 112)' }[page.is];
  if (page.list) same('the number of rows', rows.length, page.list.rows.length);
  rows.forEach((b, i) => {
    const [key, name, kind, note, flag, place = 0] = page.list.rows[i], [s, n] = [...b.children].slice(-2), e = b.children[0], fold = b.previousElementSibling;
    same('row ' + i, [b.dataset.id, s.textContent, n.textContent, b.classList.contains(page.is === 'assets' ? 'bad' : 'on')].join('|'), [key, name, note, !!flag].join('|'));
    same('the sort of ' + name, [b.parentNode.matches('.member'), !!fold, fold?.getAttribute('aria-expanded') ?? ''].join(' '), [place === 1, place > 1, place > 1 ? place === 2 : ''].join(' '));
    if (fold && fold.querySelector('svg').innerHTML !== icon(place === 2 ? 'chevdown' : 'chevright')) out.push(name + ' has another mark for ' + place);
    if (!fold && e.innerHTML !== icon(kind)) out.push(name + ' has another icon than ' + kind);
    same('the colour of ' + name + ', ' + note, colour(n), flag ? notes : 'rgb(184, 187, 193)');
  });
  if (page.is === 'assets' && page.list.count) same('the colour of the count', colour(root.querySelector('.said b')), page.failed ? 'rgb(255, 184, 107)' : 'rgb(184, 187, 193)');
  if (a) same('the name', text('h2'), a.name);
  if (!a?.loaded) return out;
  same('the lines', text('.lines div'), a.lines.join('|'));
  if (a.defaults !== null) same('the settings', text('.own > span'), a.settings);
  if (a.tris) same('the values', text('.grid .cell b'), a.tris.value + '|' + a.angle.value + '°');
  if (a.dots) for (const view of root.querySelectorAll('.views div')) {
    const { size, xyz } = a.dots, up = { 上視: 2, 前視: 1 }[view.textContent], longer = Math.max(size[0], size[up]), at = view.querySelector('path').getAttribute('d').match(/[\\d.]+ [\\d.]+(?=h0)/g) ?? [];
    let far = at.length === xyz.length / 3 ? 0 : 1;
    at.forEach((xy, i) => { const [x, y] = xy.split(' ').map(Number); far = Math.max(far, Math.abs(x - 0.5 - (xyz[3 * i] / 1000 - 0.5) * size[0] / longer), Math.abs(0.5 - y - (xyz[3 * i + up] / 1000 - 0.5) * size[up] / longer)); });
    if (!(far < 0.001)) out.push(view.textContent + ' shows its ' + xyz.length / 3 + ' points up to ' + far.toFixed(2) + ' of its size away');
  }
  return out;
})()`;

/** `open`, `check`, `done`, `cost`, `changes`, `button`, `eachWindow` are editor_panel_check.mjs's own. */
export function listParts({ base, root, outDir, open, check, done, cost, changes, button, eachWindow }) {
  const middle = (e) => `(() => { const e = ${e}; if (!e) return false; e.scrollIntoView({ block: 'nearest' }); const r = e.getBoundingClientRect(); return r.width ? [r.x + r.width / 2, r.y + r.height / 2] : false; })()`;
  const list = (tab) => `document.querySelector('.${tab} .list')`;
  /** What is in view from the top of the list down: the ids of the rows, a heading's text, null where a row is missing. */
  const inView = (tab) => `(() => {
    const l = ${list(tab)}, r = l.getBoundingClientRect(), dp = parseFloat(getComputedStyle(l).getPropertyValue('--dp')), out = [];
    const end = Math.min(r.bottom, innerHeight, ...[...l.querySelectorAll('.all > div')].slice(-1).map((e) => e.getBoundingClientRect().bottom));
    for (let y = r.top + 2; y < end; y += 14 * dp) {
      const e = document.elementFromPoint(r.left + r.width / 2, y), is = e?.closest('.row button')?.dataset.id ?? (e?.tagName === 'H3' ? e.textContent : null);
      if (!out.length || out.at(-1) !== is) out.push(is);
    }
    return out;
  })()`;
  /** The list scrolled to `y` dp, and what is in view once the browser has said so. */
  const jump = (tab, y) => `(async () => { const l = ${list(tab)}; l.scrollTop = ${y} * parseFloat(getComputedStyle(l).getPropertyValue('--dp')); await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))); return ${inView(tab)}; })()`;
  const page = (p) => p.js(`JSON.parse(game.pagePanel()).panel.page`); // what the module says about the tab that is up
  const press = async (p, id) => { await p.js(`game.pageLine(${JSON.stringify(`press ${id}`)})`); await p.step(3); };
  const key = async (p, name, code, vk, modifiers = 0) => {
    for (const type of ['keyDown', 'keyUp']) { await p.send('Input.dispatchKeyEvent', { type, key: name, code, windowsVirtualKeyCode: vk, modifiers, ...(type === 'keyDown' && name.length === 1 && !modifiers ? { text: name } : {}) }); await p.step(2); }
  };
  const ctrl = async (p, name, vk) => {
    await p.send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Control', code: 'ControlLeft', windowsVirtualKeyCode: 17, modifiers: 2 });
    await p.step(2);
    await key(p, name, `Key${name.toUpperCase()}`, vk, 2);
    await p.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Control', code: 'ControlLeft', windowsVirtualKeyCode: 17 });
    await p.step(2);
  };

  /** What the browser's file window will give. */
  const file = (p, name, bytes) => p.js(`(() => { const b = Uint8Array.from(atob('${Buffer.from(bytes).toString('base64')}'), (c) => c.charCodeAt(0)); window.showOpenFilePicker = async () => [{ getFile: async () => new File([b], ${JSON.stringify(name)}) }]; })()`);
  const JUNK = Array.from({ length: 64 }, (_, i) => (i * 3) % 256), [GLB, DOOR] = ['humanoid', 'door'].map((name) => readFileSync(new URL(`assets/starter/src/${name}.glb`, root)));
  const bring = async (p, name, bytes) => { await file(p, name, bytes); await press(p, 'asset_import'); await p.sleep(100); await p.step(3); };

  /** The two tabs and an asset's page in the window as it is, in every state that looks different: how many those are, and what
   *  is wrong with them. The scene has one asset, door, that is not loaded, and is left as it was. */
  async function states(p, picture) {
    const wrong = [];
    let count = 0;
    const look = async (what, ...lines) => { // `what`: may end with a text that is to be on the page
      for (const l of lines) await p.js(`game.pageLine(${JSON.stringify(l)})`);
      await p.step(3);
      count++;
      for (const t of [...await p.js(FITS), ...await p.js(SHOWS)]) wrong.push(`${what}: ${t}`);
      const says = what.split(': ')[1];
      if (says && !await p.js(`[...document.querySelectorAll('.page')].some((e) => e.innerText.includes(${JSON.stringify(says)}))`)) wrong.push(`${what} is not there`);
    };
    /** The last row of the list, or the last line of an asset, is clear of the window's lower edge, or above the bar there. */
    const end = async (what, of) => {
      const low = await p.js(`(async () => { const l = document.querySelector('${of} .list'), dp = parseFloat(getComputedStyle(l).getPropertyValue('--dp')), bar = !!document.querySelector('${of}.barred');
        for (let i = 0; i < 2; i++) { l.scrollTop = 1e7; await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))); }
        return (l.getBoundingClientRect().bottom - [...l.querySelectorAll('.row, .lines div')].at(-1).getBoundingClientRect().bottom) / dp - (bar ? 0 : 6); })()`);
      if (low < -0.5) wrong.push(`${what}: the last row ends ${Math.round(-low)} dp too low`);
    };
    await look('屬性, nothing selected: 沒有選取', 'deselect', 'press props');
    await look('物件, nothing selected', 'press entities');
    await end('物件', '.entities');
    await look('物件, three selected', 'select 396', 'select 397 add', 'select 398 add');
    await picture('entities');
    await look('屬性, a group: 群組', 'press props', 'group_selection 群組 1');
    await look('物件, a group: 群組 1', 'press entities');
    await p.js(`document.querySelector('.props .list').scrollTop = 0`);
    await look('屬性, a long name', 'press props', 'select 397', 'name_selection a-name-of-sixty-four-letters-that-is-longer-than-any-row-is-wide', 'group_selection 名字 很長 很長 很長 很長 很長 很長的群組');
    await look('物件, two groups', 'press entities', 'press fold 396', 'select_group 397');
    await picture('groups');
    await look('物件, as before', 'press fold 396', 'select 396', 'select 397 add', 'select 398 add', 'undo', 'undo', 'undo', 'select 396');
    await look('物件, two found', 'search 球 36');
    await look('物件, none found: 沒有結果', 'search no-such-body-anywhere-in-this-scene');
    await look('物件, playing', 'search ', 'play');
    await look('素材, one not loaded: 1 個素材，失敗 1', 'stop', 'press assets');
    await look('an asset that is not loaded: 沒有載入', 'press asset assets/door.glb');
    await look('素材, empty: 沒有素材', 'press asset_back', 'asset_remove assets/door.glb');
    const names = ['a-mesh-with-a-name-of-more-than-forty-letters_lod0.glb', 'crate.glb', 'monkey.abc'];
    for (const [i, bytes] of [GLB, JUNK, readFileSync(new URL('tests/data/simcache/monkey.abc', root))].entries()) {
      await bring(p, names[i], bytes);
      await look(names[i]);
      await end(names[i], '.asset');
      await p.js(`document.querySelector('.asset .list').scrollTop = 0`);
      if (!i) {
        await picture('asset');
        await look(`${names[i]}, set`, `press asset_tris_less assets/${names[i]}`, `press asset_angle_more assets/${names[i]}`);
        await look(`${names[i]}, as brought`, 'undo', 'undo');
        await p.js(`document.querySelectorAll('.asset .grid .cell')[1].click()`);
        await look(`${names[i]}, playing`, 'play');
        await look(`${names[i]}, stopped`, 'stop');
      }
    }
    await look('素材: 3 個素材，失敗 1', 'press asset_back');
    await picture('assets');
    await end('素材', '.assets');
    await look('素材, playing', 'play');
    await look('素材, as at first', 'stop', 'undo', 'undo', 'undo', 'undo');
    return [count, wrong];
  }

  async function fits() {
    const hall = await (await fetch(`${base}/hall.scene`)).text();
    await eachWindow('fits', async (p, label, w, h) => {
      const picture = async (name) => { if (outDir) await p.shot(`${outDir}/${name}_${label.replace(/\W+/g, '_')}${w}x${h}.png`); };
      const [count, wrong] = await states(p, picture);
      check(`fits: ${label}${w} x ${h}, the two tabs and an asset's page in ${count} states`, wrong.length === 0, wrong.slice(0, 6).join('; '));
    }, { scene: 'door.scene', files: { 'door.scene': `${hall}asset.door = assets/door.glb\n` } });
  }

  /** A step of the table does what it did. */
  async function lists() {
    const p = await open();
    const more = (s) => ({ sel: s.selection.join(' '), text_wants: undefined, asset_open: s.ui.asset_open,
      assets: s.ui.assets.map(({ name, ok, settings }) => name + (ok ? '' : ok === false ? '!' : '?') + (settings ? `[${settings.trim().replace(/\n/g, ', ')}]` : '')).join(' ') });
    const named = (rows, name) => middle(`[...document.querySelectorAll('${rows}')].find((b) => b.getClientRects().length && (b.querySelector('small')?.previousElementSibling ?? b.querySelector('small') ?? b.ariaLabel ?? b).textContent === ${JSON.stringify(name)})`);
    let was = await p.state(), typed = 0, rows = 0, bad = 0;
    for (const row of readFileSync(new URL('tests/data/editor_lists_taps.txt', root), 'utf8').split('\n')) {
      if (!row || row[0] === '#') continue;
      rows++;
      const cut = row.search(/ =( |$)/), step = row.slice(0, cut), want = row.slice(cut + 3), [verb, ...rest] = step.split(' '), what = rest.join(' ');
      let at = null; // where the tap goes; null for a step without one
      if (verb === 'tools' || verb === 'tabs') at = await p.js(middle(button(verb, what)));
      else if (verb === 'scene') at = rest.map(Number);
      else if (verb === '>') await p.js(`(() => { try { game.console(${JSON.stringify(what)}); } catch { } })()`); // what it says is in the table
      else if (verb === 'objects') at = await p.js(middle(`document.querySelector('.entities [data-id="${what}"]')`));
      else if (verb === 'row') at = await p.js(`(() => { const r = ${list('entities')}.getBoundingClientRect(), dp = parseFloat(getComputedStyle(${list('entities')}).getPropertyValue('--dp')); return [r.x + r.width / 2, r.y + (${Number(what)} + 0.5) * ${ROW} * dp]; })()`);
      else if (verb === 'search') {
        await p.tapAt(...await p.js(middle(`document.querySelector('.entities input')`)));
        for (; typed; typed--) await key(p, 'Backspace', 'Backspace', 8);
        if (what) await p.send('Input.insertText', { text: what });
        typed = [...what].length;
      } else if (verb === 'assets') at = await p.js(what === '匯入' ? middle(`document.querySelector('.assets .head button')`) : named('.assets .row button', what));
      else if (verb === 'page') at = await p.js(middle(`[...document.querySelectorAll('.asset button')].find((b) => b.getClientRects().length && (b.querySelector('small')?.textContent ?? b.getAttribute('aria-label') ?? b.textContent) === ${JSON.stringify(what)})`));
      else if (verb === 'pick') await file(p, rest.slice(1).join(' '), readFileSync(new URL(rest[0], root)));
      else if (verb === 'broken') await file(p, what, JUNK);
      else if (verb === 'notes') await file(p, what, 'A');
      else if (verb === 'cancel') await p.js(`window.showOpenFilePicker = async () => { throw new DOMException('', 'AbortError'); }; 1`);
      if (at) await p.tapAt(...at);
      if (verb === 'assets') await p.sleep(100); // the file is read
      await p.step(3);
      const is = await p.state(), got = at === false ? 'no such button' : changes(was, is, more);
      was = is;
      if (got !== want) {
        check(`lists: row ${rows} \`${step}\``, false, `${got}, not ${want}`);
        if (++bad > 3) break; // one that went wrong takes the next ones with it
      }
    }
    check(`lists: ${rows} steps change what they changed when the module drew the lists`, bad === 0, was.hash);
    done('lists', p);
  }

  /** 10,007 bodies and 302 assets on a phone. */
  async function rows() {
    const hall = await (await fetch(`${base}/hall.scene`)).text(), [bodies, assets] = BIG;
    const p = await open({ scene: 'big.scene', files: { 'big.scene': bigScene(hall) }, phone: true, density: 1 });
    const most = (tab) => p.js(`${list(tab)}.querySelectorAll('.row').length`), top = (tab) => p.js(`${list(tab)}.scrollTop / parseFloat(getComputedStyle(${list(tab)}).getPropertyValue('--dp'))`);
    await press(p, 'entities');
    let seen = await p.js(inView('entities'));
    check('rows: 物件 opens with the selected body second from the top', `${seen.slice(0, 3)}` === '395,396,397', `${seen}`);
    // jumps, as the scroll bar or a script makes them
    const bad = [], high = bodies * ROW - (await p.js(`${list('entities')}.clientHeight`));
    let much = 0;
    for (let i = 0, y = 0; i < 40; i++, y = (y * 7919 + 104729) % high) {
      const to = [0, high, 1, high - 1][i] ?? y;
      seen = await p.js(jump('entities', to));
      much = Math.max(much, await most('entities'));
      const first = Math.floor((to + 2) / ROW);
      if (seen.length < 4 || seen.some((id, k) => id !== String(first + k))) bad.push(`${to}: ${seen}`);
    }
    check(`rows: after each of 40 jumps in ${bodies} rows the right ones are there, at most 60 on the page`, bad.length === 0 && much <= 60, `${much} at most; ${bad.slice(0, 3).join('; ')}`);
    const all = new Set(), end = assets * ROW + 6 * HEAD;
    await press(p, 'assets');
    for (let y = 0; y < end; y += 3 * ROW) for (const id of await p.js(jump('assets', y))) all.add(id);
    const heads = [...all].filter((id) => !id?.startsWith('assets/prop_'));
    check(`rows: all ${assets} assets come by, under three headings`, `${heads}` === '網格,音效,模擬快取' && all.size === assets + 3, `${all.size - heads.length}, and ${heads.map(String)}`);
    // hard flicks: wherever the browser is, its rows are on the page before it is drawn. (How fast that is drawn depends on the
    // machine: with the CPU at a quarter of its speed the lines between the rows show for a moment, without the rows.)
    await press(p, 'entities');
    await p.js(jump('entities', 0));
    await p.js(`(() => { window.holes = []; window.looks = 0; window.watch = true; const look = () => { if (!watch) return; looks++; const at = ${inView('entities')}; if (at.includes(null)) holes.push(Math.round(${list('entities')}.scrollTop) + ': ' + at); requestAnimationFrame(look); }; requestAnimationFrame(look); })()`);
    const box = await p.js(`(() => { const r = ${list('entities')}.getBoundingClientRect(); return [r.x + r.width / 2, r.bottom - 10]; })()`);
    for (let n = 0; n < 8; n++) {
      const start = Date.now();
      await p.touch('touchStart', [[...box, 1]], start / 1000);
      for (let i = 1; i <= 8; i++) { p.touch('touchMove', [[box[0], box[1] - 32 * i, 1]], start / 1000 + i * 0.016); await p.sleep(Math.max(0, start + i * 16 - Date.now())); }
      await p.touch('touchEnd', [], start / 1000 + 0.13);
      await p.sleep(60);
    }
    const flying = await top('entities');
    await p.tapAt(...await p.js(middle(`document.querySelector('.entities input')`))); // the list still moves
    await p.send('Input.insertText', { text: '球' });
    await p.sleep(600);
    const [holes, looks] = await p.js('(() => { watch = false; return [holes, looks]; })()');
    check('rows: no row is missing in any frame of 8 hard flicks', flying > 3000 && holes.length === 0, `${Math.round(flying)} dp, ${looks} frames; ${holes.slice(0, 3).join('; ')}`);
    seen = await p.js(inView('entities'));
    check('rows: a search ends the flick and starts at the top', (await top('entities')) === 0 && seen[0] === '330' && !seen.includes(null), `at ${await top('entities')} dp: ${seen}`);
    const ms = [await cost(p, 'window.shell.panel.poll();', 0.5)];
    await p.js(`game.pageLine('search ')`);
    await p.step(3);
    ms.push(await cost(p, 'window.shell.panel.poll();', 0.5));
    check(`cost: 物件 takes at most 0.5 ms per frame with ${bodies} bodies, with a search and without`, ms.every((v) => v > 0 && v <= 0.5), ms.map((v) => v.toFixed(3)).join(' and '));
    // the place
    await p.line('deselect');
    await p.js(jump('entities', 100 * ROW + 20));
    await p.js(`game.pageLine('press assets')`);
    await p.step(3);
    const other = await p.js(jump('assets', 120 * ROW)), asset = other.find((id) => id.startsWith('assets/prop_'));
    await p.js(`game.pageLine('press asset ${asset}')`);
    await p.step(3);
    const inside = await p.js(`!document.querySelector('.asset').hidden && document.querySelector('.assets').hidden`);
    await p.js(`game.pageLine('press asset_back')`);
    await p.step(3);
    const back = [await top('assets'), await p.js(inView('assets'))];
    await press(p, 'entities');
    const place = [await top('entities'), await p.js(inView('entities'))];
    check('rows: a list is where it was after 返回 and after another tab', inside && back[0] === 120 * ROW && `${back[1]}` === `${other}` && place[0] === 100 * ROW + 20 && place[1][0] === '100', `素材 ${back[0]}: ${back[1].slice(0, 3)}; 物件 ${place[0]}: ${place[1].slice(0, 3)}`);
    done('rows', p);
    // names as a scene written by hand can have them
    const names = [`a "quoted" 'name'.glb`, '<img src=x onerror=alert(1)>.glb', 'a\ttab.glb', '\u202e.gnp.glb', '👩\u200d👩.wav', 'c/d e f.mp3', 'UPPER.GLB', 'dir/'].map((name) => `assets/${name}`);
    const q = await open({ scene: 'odd.scene', files: { 'odd.scene': hall + names.map((name, i) => `asset.odd_${i} = ${name}\n`).join('') } }), lost = [];
    await press(q, 'assets');
    for (const name of names) {
      const at = await q.js(middle(`[...document.querySelectorAll('.assets .row button')].find((b) => b.dataset.id === ${JSON.stringify(name)})`));
      if (at) await q.tapAt(...at);
      await q.step(3);
      if ((await page(q)).asset?.path !== name) lost.push(name);
      await press(q, 'asset_back');
    }
    check(`rows: ${names.length} odd names, a tap on each opens its own asset`, lost.length === 0, JSON.stringify(lost));
    done('rows, odd names', q);
  }

  const field = `document.querySelector('.entities input')`;
  /** Everything a key or a tap could change, as text. */
  const all = async (p) => { const s = await p.state(); return JSON.stringify([s.hash, s.selection, s.playing, s.journal, s.refused, s.touch.cam, s.ui.tool, s.ui.panel, s.ui.tab, s.ui.pop, s.ui.clicks]); };
  /** What the field holds, what the module looks for, and how many bodies it finds. */
  const looks = async (p) => { const { query, list: { count } } = await page(p); return [await p.js(`${field}.value`), query, count].join('|'); };

  async function typing() {
    const p = await open(), focused = () => p.js(`document.activeElement === ${field}`), focus = async () => { await p.tapAt(...await p.js(middle(field))); return focused(); };
    const clear = async () => { await p.js(`${field}.select()`); await key(p, 'Delete', 'Delete', 46); };
    await press(p, 'entities');
    await p.line('add_box 0 9 0 0.5 0.5 0.5 1'); // for Ctrl+Z to take back, where it is the editor's
    const opened = await focus(), was = await all(p);
    for (const [name, code, vk] of [['v', 'KeyV', 86], ['b', 'KeyB', 66], ['m', 'KeyM', 77], [' ', 'Space', 32], ['h', 'KeyH', 72], ['Home', 'Home', 36], ['Delete', 'Delete', 46], ['End', 'End', 35], ['Backspace', 'Backspace', 8],
      ['ArrowLeft', 'ArrowLeft', 37], ['x', 'KeyX', 88], ['F5', 'F5', 116], ['PageDown', 'PageDown', 34]]) await key(p, name, code, vk);
    for (const [name, vk] of [['z', 90], ['y', 89], ['c', 67], ['d', 68], ['f', 70]]) await ctrl(p, name, vk);
    await key(p, 'Tab', 'Tab', 9);
    check('typing: 19 keys that are shortcuts elsewhere edit the text and nothing else', opened && (await looks(p)) === 'bmx |bmx |0' && (await all(p)) === was && (await focused()), `${await looks(p)}, focused ${await focused()}, the rest ${(await all(p)) === was ? 'as it was' : `${was}, then ${await all(p)}`}`);
    const glass = await p.js(middle(`document.querySelector('.search svg')`)), ways = [await focused()];
    await p.tapAt(...glass); // it is typed in: a tap on its icon changes nothing
    ways.push(await focused());
    await key(p, 'Escape', 'Escape', 27);
    ways.push(await focused());
    await p.tapAt(...glass);
    ways.push(await focused());
    check('typing: a tap on the icon of the search field is a tap on the field', `${ways}` === 'true,true,false,true', `${ways}`);
    const nothing = await p.js(`(() => { const e = document.querySelector('.entities .empty'), r = e.getBoundingClientRect(); return document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2) === e ? e.textContent : ''; })()`);
    check('typing: 沒有結果 where no body has the text', nothing === '沒有結果', nothing);
    // an input method: 注音 shows symbols until they are a character
    const compose = async (q, text) => { await q.send('Input.imeSetComposition', { text, selectionStart: text.length, selectionEnd: text.length }); await q.step(2); return looks(q); };
    const commit = async (q, text) => { await q.send('Input.insertText', { text }); await q.step(2); return looks(q); };
    await clear();
    const empty = await looks(p), steps = [];
    for (const text of ['ㄑ', 'ㄑㄧ', 'ㄑㄧㄡ', 'ㄑㄧㄡˊ']) steps.push(await compose(p, text));
    check('typing: the symbols of a character that is not finished look for nothing', steps.every((t) => t.endsWith('||414')) && empty === '||414', `${empty}; ${steps}`);
    const found = [await commit(p, '球'), await commit(p, ' 33')];
    check('typing: the finished character does, and so does what comes after it', `${found}` === '球|球|35,球 33|球 33|10', `${found}`);
    // others show letters (拼音), characters that stand for a part (倉頡) or strokes; a phone's keyboard may compose a number like a word
    const halves = [];
    for (const text of ['q', 'qiu', '一', '一土戈十水', '㇐㇐丨']) { await clear(); halves.push(await compose(p, text)); }
    await clear();
    const live = [await compose(p, '4'), await compose(p, '40')];
    check('typing: nor do letters, parts and strokes; digits are looked for as they come', halves.every((t) => t.endsWith('||414')) && `${live}` === '4|4|90,40|40|14', `${halves}; ${live}`);
    // a tap elsewhere while a character is half done: it does what it would have done, and the half character is dropped
    const left = [];
    for (const [before, half] of [['', 'ㄑㄧㄡ'], ['', 'qiu'], ['方塊 39', '一土'], ['方塊 39', '球']]) {
      await focus();
      await clear();
      if (before) await commit(p, before);
      const count = (await looks(p)).split('|')[2];
      await compose(p, half);
      const id = (await p.js(inView('entities')))[1];
      await p.tapAt(...await p.js(middle(`document.querySelector('.entities [data-id="${id}"]')`)));
      const now = [await looks(p), (await p.state()).selection.join(), await focused()];
      if (`${now}` !== `${before}|${before}|${count},${id},false`) left.push(`${half} after ${before || 'nothing'}, a tap on ${id}: ${now}`);
    }
    check('typing: a tap on a row while a character is half done selects that body, and the search is as before', left.length === 0, left.join('; '));
    await focus();
    await clear();
    // what ends it, and does what it would have done; then the keys are the editor's again
    const ends = [], undone = async () => { const n = (await p.lines()).length; await ctrl(p, 'z', 90); const got = (await p.lines()).slice(n); if (`${got}` === 'undo') await p.line('redo'); return got; };
    for (const [how, end] of [['Enter', () => key(p, 'Enter', 'Enter', 13)], ['Esc', () => key(p, 'Escape', 'Escape', 27)], ['a tap beside the list', async () => p.tapAt(...await p.js(middle(button('tools', '選取'))))]]) {
      const from = [await focus(), await undone()], panel = (await p.state()).ui.panel;
      await end();
      ends.push(`${how}: ${from[0]} ${from[1]}|, ${await focused()} ${await undone()}, panel ${panel === (await p.state()).ui.panel}`);
    }
    check('typing: Enter, Esc and a tap elsewhere end it, then Ctrl+Z is the undo', ends.every((t) => / true \|, false undo, panel true$/.test(` ${t.split(': ')[1]}`)), ends.join('; '));
    await focus();
    await clear();
    await commit(p, '方塊 40');
    await p.tapAt(...await p.js(middle(`document.querySelector('.entities .row button')`)));
    const row = [await focused(), (await p.state()).selection.join(), await looks(p)];
    check('typing: a tap on a row ends it and selects the body, the search stays', `${row}` === 'false,40,方塊 40|方塊 40|1', `${row}`);
    await press(p, 'props');
    await press(p, 'entities');
    check('typing: the search is still there after another tab', (await looks(p)) === '方塊 40|方塊 40|1', await looks(p));
    // any text at all, and more of it than fits
    await focus();
    await clear();
    const odd = `"\\<b>&\u202e🙂‍👩'\` ;search x`, kept = [await commit(p, odd)];
    await clear();
    kept.push((await commit(p, '塊'.repeat(300))).split('|').map((t) => t.length).join());
    await clear();
    check('typing: any characters, 200 at most', kept[0] === `${odd}|${odd}|0` && kept[1] === '200,200,1' && (await looks(p)) === '||414', JSON.stringify([...kept, await looks(p)]));
    done('typing', p);
    const m = await open({ mouse: true });
    await press(m, 'entities');
    await m.tapAt(...await m.js(middle(field)));
    const desk = [await compose(m, 'pi'), await compose(m, '方'), await commit(m, '方')];
    check("typing: a computer's input method looks for nothing until the word is chosen", `${desk}` === 'pi||413,方||413,方|方|359', `${desk}`);
    done('typing', m);
  }

  async function held() { // fingers on rows
    const p = await open({ phone: true }), at = (id) => p.js(middle(`document.querySelector('.entities [data-id="${id}"]')`)), top = () => p.js(`${list('entities')}.scrollTop`);
    const lift = async () => { await p.touch('touchEnd', []); await p.step(25); };
    await press(p, 'entities');
    await p.line('deselect');
    await p.step(3);
    await p.js(jump('entities', 0));
    const was = await all(p), [low, up] = [await at(4), await at(1)];
    await p.drag(low, up);
    check('held: a finger from row to row scrolls and selects nothing', (await top()) > 100 && (await all(p)) === was, `at ${await top()} px`);
    const flick = async () => { // the list goes on after it
      await p.js(jump('entities', 0));
      const start = Date.now();
      await p.touch('touchStart', [[...low, 1]], start / 1000);
      for (let i = 1; i <= 8; i++) { await p.touch('touchMove', [[low[0], low[1] - 16 * i, 1]], start / 1000 + i * 0.016); await p.sleep(Math.max(0, start + i * 16 - Date.now())); }
      await p.touch('touchEnd', [], start / 1000 + 0.13);
    };
    await p.js(TOUCHED(`document.querySelector('.entities .list')`));
    await flick();
    await p.sleep(2000);
    const free = await top(), stops = [];
    for (let i = 0; i < 16 && stops.length < 4; i++) {
      await flick();
      await p.sleep(40 + 40 * (i % 4));
      await p.touch('touchStart', [[...up, 1]], Date.now() / 1000);
      await p.sleep(60);
      await p.touch('touchEnd', [], Date.now() / 1000);
      await p.sleep(200);
      await p.step(3);
      const y = await top(), same = (await all(p)) === was;
      if (y < free - 20 && !(await p.js('window.still'))) stops.push(same); // else it had stopped by itself: that was a tap
      if (!same) { await p.line('deselect'); await p.step(3); }
    }
    check('held: one that stops the moving list selects nothing', stops.length > 1 && stops.every((v) => v), `the list goes ${Math.round(free)} px by itself; ${stops}`);
    await p.line('deselect');
    await p.step(3);
    // what the finger is on goes away or moves before it lifts, there or over the scene: it presses nothing and turns no camera
    const gone = [];
    for (const [what, act, back, want] of [['a body above goes', () => p.line('delete_body 1'), () => p.line('undo'), 4], ['the body goes', () => p.line('delete_body 3'), () => p.line('undo'), 4],
      ['a search', () => p.js(`game.pageLine('search 球')`), () => p.js(`game.pageLine('search ')`), 333], ['another tab', () => press(p, 'assets'), () => press(p, 'entities'), '']]) for (const far of [false, true]) {
      await p.js(jump('entities', 0));
      const spot = await at(3);
      await p.touch('touchStart', [[...spot, 1]]);
      await p.step();
      await act();
      await p.step(3);
      const now = await all(p), over = await p.js(`document.elementFromPoint(${spot})?.closest('.row button')?.dataset.id ?? ''`);
      if (far) for (let i = 1; i <= 4; i++) { await p.touch('touchMove', [[spot[0] - 90 * i, spot[1], 1]]); await p.step(); }
      await lift();
      if ((await all(p)) !== now || over !== String(want)) gone.push(`${what}${far ? ', lifted over the scene' : ''}: ${now}, then ${await all(p)}, under it ${over}`);
      await back();
      await p.step(3);
    }
    check('held: a row that goes away or moves under a finger is not pressed, nor is the one that takes its place', gone.length === 0, gone.join('; '));
    // a page that goes and comes back, or a menu that opens and closes, while a finger rests on one of its buttons
    const [bin, plus, crate] = ['.asset [aria-label="移除"]', '.props .bar [aria-label="增加"]', 'asset assets/hero.glb'], through = [];
    await press(p, 'assets');
    await bring(p, 'hero.glb', GLB);
    for (const [tab, spot, ...ways] of [['entities', '.entities [data-id="3"]', ['props', 'entities'], ['more'], ['more', 'more']], ['props', plus, ['entities', 'props'], ['more', 'more']],
      ['assets', bin, ['props', 'assets'], ['asset_back', crate], ['more', 'more']]]) for (const way of ways) {
      await p.line(tab === 'props' ? 'select 396' : 'deselect'); // 物件 goes to the body that is selected
      await press(p, tab);
      if (tab === 'entities') await p.js(jump('entities', 0));
      let at = null; // the row comes with the frame after the scroll, which on a slow machine is not the next one
      for (let i = 0; i < 40 && !at; i++) { if (i) await p.sleep(50); at = await p.js(middle(`document.querySelector('${spot}')`)); }
      if (!at) { through.push(`${spot} is not there`); break; }
      await p.touch('touchStart', [[...at, 1]]);
      await p.step();
      for (const id of way) await press(p, id);
      const now = await all(p);
      await lift();
      if ((await all(p)) !== now) through.push(`${spot}, ${way.join(' and ')}: ${now}, then ${await all(p)}`);
      if (await p.js(`!!JSON.parse(game.pagePanel()).panel.menu`)) await press(p, 'more');
    }
    check('held: a button whose page went away and came back, or that was under a menu, is not pressed', through.length === 0, through.join('; '));
    const y = () => p.js(`${list('asset')}.scrollTop`);
    await press(p, 'assets');
    await p.js(`${list('asset')}.scrollTop = 40`);
    await press(p, 'props');
    await press(p, 'assets');
    const place = [await y()];
    await press(p, 'asset_back');
    await press(p, crate);
    place.push(await y());
    for (const bytes of [DOOR, GLB]) { // another file of its name, by 匯入 among the shapes, which are there while the panel is closed
      const was = (await page(p)).asset.tris.value;
      await p.js(`${list('asset')}.scrollTop = 40`);
      await press(p, 'close');
      await file(p, 'hero.glb', bytes);
      await press(p, 'import');
      await p.sleep(100);
      await p.step(3);
      const { path, tris } = (await page(p))?.asset ?? {};
      place.push(path === 'assets/hero.glb' && tris.value !== was ? await y() : `${path}: not brought`);
    }
    check("held: an asset's page is where it was after another tab, and at its top when it is opened or brought again", `${place}` === '40,0,0,0', `${place}`);
    await press(p, 'entities');
    await p.line('deselect');
    await p.step(3);
    // two hands: one turns the camera, the other uses the list
    const cam = async () => (await p.state()).touch.cam.join(), scene = [300, 330], turned = [await cam()];
    await p.js(jump('entities', 0));
    const row = await at(2), turn = async (n, more = []) => { for (let i = 1; i <= 4; i++) { await p.touch('touchMove', [[scene[0] - 8 * (4 * n + i), scene[1], 1], ...more]); await p.step(); } turned.push(await cam()); };
    await p.touch('touchStart', [[...scene, 1]]);
    await p.step();
    await turn(0);
    await p.touch('touchStart', [[scene[0] - 32, scene[1], 1], [...row, 2]]);
    await p.step();
    await p.touch('touchEnd', [[...row, 2]]);
    await p.step(3);
    const picked = (await p.state()).selection.join();
    await turn(1);
    await p.touch('touchStart', [[scene[0] - 64, scene[1], 1], [...low, 3]]);
    for (let i = 1; i <= 15; i++) { await p.touch('touchMove', [[scene[0] - 64, scene[1], 1], [low[0], low[1] - 12 * i, 3]]); await p.sleep(20); }
    const pulled = await top(), seen = await p.js(inView('entities'));
    await turn(2, [[low[0], low[1] - 180, 3]]);
    await lift();
    check('held: one hand turns the camera, the other taps a row and pulls the list', picked === '2' && Math.abs(pulled - 180) <= 12 && !seen.includes(null) && new Set(turned).size === 4 && (await p.state()).selection.join() === '2', `selected ${picked}, pulled 180 px: at ${pulled}, ${seen}, ${new Set(turned).size} cameras`);
    done('held', p);
    // a computer: the mouse
    const m = await open({ mouse: true, density: 1 }), l = list('entities');
    await m.fit(1280, 720);
    await press(m, 'entities');
    await m.js(jump('entities', 0));
    await m.sleep(400); // the browser is done with the finger that opened the panel only a moment later
    const box = await m.js(`(() => { const r = ${l}.getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom]; })()`), third = [(box[0] + box[2]) / 2, box[1] + 2.5 * ROW], light = () => m.js(`getComputedStyle(document.querySelector('.entities [data-id="2"]')).backgroundImage`);
    const shades = [await light()];
    await m.point('mouseMoved', ...third);
    shades.push(await light());
    for (const type of ['mousePressed', 'mouseReleased']) { await m.point(type, ...third); await m.step(3); }
    check('mouse: a row is lit under it, a click selects its body', shades[0] === 'none' && shades[1] !== 'none' && (await m.state()).selection.join() === '2', `${shades}; ${(await m.state()).selection}`);
    await m.point('mouseWheel', ...third, { deltaX: 0, deltaY: 5000 });
    await m.sleep(500);
    const wheel = [await m.js(`${l}.scrollTop`), await m.js(inView('entities'))];
    const thumb = await m.js(`(() => { const l = ${l}, r = l.getBoundingClientRect(); return r.top + 16 + l.scrollTop / (l.scrollHeight - l.clientHeight) * (r.height - 32); })()`); // the middle of its 32 px
    await m.point('mousePressed', box[2] - 3, thumb);
    for (let y = thumb; y < 760; y += 40) await m.point('mouseMoved', box[2] - 3, Math.min(y, 719));
    await m.point('mouseReleased', box[2] - 3, 715);
    await m.sleep(300);
    const bar = [await m.js(`${l}.scrollHeight - ${l}.clientHeight - ${l}.scrollTop`), await m.js(inView('entities'))];
    check('mouse: the wheel and the scroll bar go through the list, no row is missing', wheel[0] > 4000 && !wheel[1].includes(null) && bar[0] < 60 && !bar[1].includes(null) && bar[1].at(-1) === '412' && (await m.state()).selection.join() === '2', `wheel to ${wheel[0]}: ${wheel[1]}; bar to ${bar[0]} px from the end: ${bar[1]}`);
    done('held', m);
  }

  async function told() { // what a screen reader is told, as Chrome hands it on
    const p = await open(), says = async () => { // of the page that is up
      const { nodes } = await p.send('Accessibility.getFullAXTree'), by = new Map(nodes.map((n) => [n.nodeId, n])), out = [];
      const walk = (n, inside) => {
        const role = n.role?.value, is = Object.fromEntries((n.properties ?? []).map((q) => [q.name, q.value.value])), on = inside || role === 'tabpanel';
        if (on && !n.ignored && !/^(generic|none|StaticText|InlineTextBox)$/.test(role)) out.push([role, n.name?.value, is.selected && '(selected)', is.pressed === 'true' && '(pressed)', is.disabled && '(off)', is.multiselectable && '(several)'].filter(Boolean).join(' '));
        for (const id of n.childIds ?? []) if (by.has(id)) walk(by.get(id), on);
      };
      walk(nodes[0], false);
      return out;
    };
    const places = () => p.js(`[...document.querySelectorAll('.page:not([hidden]) [aria-posinset]')].map((e) => e.getAttribute('aria-posinset') + '/' + e.getAttribute('aria-setsize')).join(' ')`);
    await p.send('Accessibility.enable');
    await press(p, 'entities');
    await p.js(`game.pageLine('search 球 36')`);
    await p.line('select 361');
    await p.step(3);
    let is = [...await says(), await places()], want = ['tabpanel 物件', 'textbox 搜尋', 'listbox 物件 (several)', ...[360, 361, 362, 363, 364, 365, 366].map((n) => `option 球 ${n} flame${n === 361 ? ' (selected)' : ''}`), '1/7 2/7 3/7 4/7 5/7 6/7 7/7'];
    check('told: 物件, its search, the rows, which are selected, how many there are', `${is}` === `${want}`, `${is}`);
    await press(p, 'assets');
    await bring(p, 'crate.glb', JUNK);
    await bring(p, 'hero.glb', GLB);
    is = await says(); // a new asset's page comes up
    want = ['tabpanel 素材', 'button 返回', 'heading hero.glb', 'button 移除', 'image 上視', 'image 前視', 'button 碰撞面數 180 (pressed)', 'button 平滑角度 5°', 'button 預設 (off)', 'button 減少', 'button 增加 (off)'];
    check("told: an asset's page, its two pictures, which value is chosen, what is off", `${is}` === `${want}`, `${is}`);
    await press(p, 'asset_back');
    is = [...await says(), await places()];
    want = ['tabpanel 素材', 'button 匯入', 'list 網格', 'listitem', 'button crate 失敗', 'listitem', 'button hero 14.2 KB', '1/2 2/2'];
    check('told: 素材, each kind as a list with its name, the assets, which failed', `${is}` === `${want}`, `${is}`);
    done('told', p);
  }

  return { lists, rows, typing, held, told, fits };
}
