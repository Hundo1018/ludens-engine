// Screenshots of the editor's screens, to put beside their design boards (README "Editor module").
// usage: node scripts/editor_look.mjs <chrome> <url> <out-dir> <script> [density]
// The script has one step per line (# starts a comment):
//   clear                 delete every body but the floor
//   run <file>            every line of a file as console lines
//   line <text>           one console line
//   tap <rects path>      tap a control: `rail 5`, `strip 0`, `status` (state().ui.rects)
//   page <n> <css>        tap the n-th element of the page the panel shows that matches, scrolled into view first
//   menu <label>          tap the open menu's item with this label
//   at <x> <y>            tap a point (CSS px)
//   drag <x0> <y0> <x1> <y1>
//   pick <file> <name>    the next file dialog hands back this file under this name
//   type <text>           text into the field that has the focus
//   frames <n>            run n frames
//   shot <name>           save the window, with the panel the page draws, as <out-dir>/<name>.png
import { mkdirSync, readFileSync } from 'node:fs';
import { openPage } from './editor_page.mjs';

const [chrome, url, outDir, scriptFile, density = '2'] = process.argv.slice(2);
mkdirSync(outDir, { recursive: true });
const p = await openPage({ chrome, url, density: Number(density) });
const rows = readFileSync(scriptFile, 'utf8').split('\n');
for (const raw of rows) {
  const text = raw.replace(/(^|\s)#.*$/, '').trim();
  if (!text) continue;
  const [verb, ...rest] = text.split(/\s+/), arg = text.slice(verb.length).trim();
  if (verb === 'run') {
    const lines = readFileSync(arg, 'utf8').split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
    for (let i = 0; i < lines.length; i++) { await p.line(lines[i]); if (i % 16 === 15) await p.step(); }
    await p.step(2);
  } else if (verb === 'clear') {
    for (const h of (await p.state()).bodies.slice(1)) await p.line(`delete_body ${h}`);
    await p.step(2);
  } else if (verb === 'line') { await p.line(arg); await p.step(2); }
  else if (verb === 'menu') {
    const at = await p.item(arg);
    if (at) await p.tap(...at); else p.problems.push(`${text}: no such item in the open menu`);
  } else if (verb === 'tap') {
    let r = (await p.state()).ui.rects[rest[0]]; // canvas px, touches are CSS px
    if (rest[1] !== undefined) r = r?.at(Number(rest[1]));
    if (!r || !(r[2] > 0)) { p.problems.push(`${text}: no such control on screen`); continue; }
    await p.tap((r[0] + r[2] / 2) / p.density, (r[1] + r[3] / 2) / p.density);
  } else if (verb === 'page') {
    const at = await p.js(`(() => { const e = [...document.querySelectorAll(${JSON.stringify(`.page:not([hidden]) ${rest.slice(1).join(' ')}`)})].filter((e) => e.getClientRects().length)[${rest[0]}]; e?.scrollIntoView({ block: 'nearest' }); const r = e?.getBoundingClientRect(); return r ? [r.x + r.width / 2, r.y + r.height / 2] : null; })()`);
    if (at) await p.tap(...at); else p.problems.push(`${text}: no such element on the page`);
  } else if (verb === 'at') await p.tap(Number(rest[0]), Number(rest[1]));
  else if (verb === 'drag') await p.drag([Number(rest[0]), Number(rest[1])], [Number(rest[2]), Number(rest[3])]);
  else if (verb === 'pick') {
    const b64 = readFileSync(rest[0]).toString('base64');
    await p.js(`(() => { const b = Uint8Array.from(atob('${b64}'), (c) => c.charCodeAt(0));
      window.showOpenFilePicker = async () => [{ getFile: async () => new File([b], ${JSON.stringify(rest[1])}) }]; return 1; })()`);
  } else if (verb === 'type') { await p.send('Input.insertText', { text: arg }); await p.step(3); }
  else if (verb === 'frames') { for (let i = 0; i < Number(rest[0]); i++) { await p.step(); if (i % 10 === 9) await p.sleep(20); } }
  else if (verb === 'shot') { await p.shot(`${outDir}/${rest[0]}.png`); console.log(`shot ${rest[0]}`); }
  else p.problems.push(`unknown step: ${text}`);
}
const st = await p.state();
console.log(`bodies ${st.bodies.length}, refused ${st.refused}, messages ${JSON.stringify(st.messages.slice(-3))}`);
if (st.refused) p.problems.push(`${st.refused} lines refused`);
p.close();
for (const q of p.problems) console.log('PROBLEM', q);
process.exit(p.problems.length ? 1 : 0);
