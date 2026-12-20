// The os_* imports in a real Chrome (ludens-engine #8), driven over DevTools: see scripts/os_web_check.py.
// usage: node scripts/os_web.mjs <chrome> <url> <tmp dir>    prints one JSON object: { checks: [[label, ok, detail]] }
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, url, work, timeoutS = '90'] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'os-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', `--user-data-dir=${profile}`, '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.error('os_web: timed out'); done(1); }, (Number(timeoutS) + 4 * Number(process.env.DOWNLOAD_ROUNDS || 0)) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const connect = async (wsUrl) => {
  const ws = new WebSocket(wsUrl);
  await new Promise((r) => ws.addEventListener('open', r));
  let id = 0; const pending = new Map(); const handlers = new Map();
  ws.addEventListener('message', (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
    if (m.method) handlers.get(m.method)?.(m.params);
    if (m.method === 'Runtime.exceptionThrown') console.error('page exception:', m.params.exceptionDetails.exception?.description);
  });
  const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  return { send, on: (m, f) => handlers.set(m, f) };
};
const browser = await connect(version.webSocketDebuggerUrl);
const page = await connect(target.webSocketDebuggerUrl);
const origin = new URL(url).origin;
await browser.send('Browser.grantPermissions', { origin, permissions: ['clipboardReadWrite', 'clipboardSanitizedWrite'] });
await browser.send('Browser.setDownloadBehavior', { behavior: 'allow', downloadPath: work, eventsEnabled: true });
// Chrome makes the file under its final name, empty, when the download starts and renames the written .crdownload over
// it at the end (#427: parity (b) run 50578618249 read export.bin at 0 bytes). A download is read once its
// Browser.downloadProgress says completed, never when its name first shows up in the directory.
const downloads = new Map(); // suggested file name -> { guid, state }
browser.on('Browser.downloadWillBegin', (p) => downloads.set(p.suggestedFilename, { guid: p.guid, state: 'inProgress' }));
browser.on('Browser.downloadProgress', (p) => { for (const d of downloads.values()) if (d.guid === p.guid) d.state = p.state; });
const downloaded = async (name, ms = 10000) => {
  for (let t = 0; t < ms; t += 25) {
    const d = downloads.get(name);
    if (d && d.state !== 'inProgress') return d.state === 'completed' ? readFileSync(join(work, name)) : null;
    await new Promise((r) => setTimeout(r, 25));
  }
  return null;
};
await page.send('Runtime.enable');
await page.send('Page.enable');
await page.send('DOM.enable');
await page.send('Emulation.setFocusEmulationEnabled', { enabled: true });
await page.send('Page.navigate', { url });
const js = async (expression, userGesture = false) => {
  const m = await page.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture });
  if (m.error) throw new Error(m.error.message);
  const r = m.result;
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
for (let i = 0; i < 300 && !(await js('Boolean(window.os) || Boolean(window.osError)')); i++) await sleep(100);
const err = await js('window.osError');
if (err || !(await js('Boolean(window.os)'))) { console.error('os_web: page error:', err); done(1); }

const checks = [];
const check = (label, ok, detail = '') => { checks.push([label, !!ok, detail]); };
const until = async (expr, ms = 3000) => { for (let t = 0; t < ms; t += 25) { const v = await js(expr); if (v) return v; await sleep(25); } return null; };

// ---- clipboard: navigator.clipboard with the permission granted
{
  const text = 'hello 中文 clipboard';
  const rc = await js(`(() => { const [p, l] = os.ra.str_in(${JSON.stringify(text)}); return os.ra.call("p_clip_write", p, l); })()`);
  await sleep(100);
  const got = await js('navigator.clipboard.readText()');
  check('clipboard: os_clipboard_write reaches the system clipboard (UTF-8 intact)', rc === 0 && got === text, `rc ${rc}, read ${JSON.stringify(got)}`);
  await js('navigator.clipboard.writeText("from the page 文")');
  await js('os.ra.call("p_clip_request")');
  const pk = await until('os.pkt(os.ra, os.a)');
  check('clipboard: os_clipboard_read_request returns the clipboard through os_poll', pk && pk.kind === 1 && pk.text === 'from the page 文', JSON.stringify(pk));
}
// ---- files in the origin-private file system, then the directory list
{
  const rc = await js(`(() => { const d = Uint8Array.from({ length: 1000 }, (_, i) => (i * 7 + 3) & 255); const p = os.ra.alloc(1000); os.ra.put(p, d);
    const [a, l] = os.ra.str_in("saves/slot1.bin"); return os.ra.call("p_file_write", a, l, p, 1000n); })()`);
  // no pause: the read is queued right after the write and must still see it (os_host's storage calls run in order)
  await js('(() => { const [a, l] = os.ra.str_in("saves/slot1.bin"); return os.ra.call("p_file_request", 77, a, l); })()');
  const pk = await until('os.pkt(os.ra, os.a)');
  const same = pk && pk.payload.length === 1000 && pk.payload.every((v, i) => v === ((i * 7 + 3) & 255));
  check('files: a 1000-byte write to OPFS reads back byte for byte', rc === 0 && pk?.kind === 2 && pk?.id === 77 && pk?.status === 0 && same, pk ? `status ${pk.status}, ${pk.payload.length} bytes` : 'no packet');
  await js('(() => { const [a, l] = os.rb.str_in("saves"); return os.rb.call("p_dir", 5, a, l); })()');
  const d = await until('os.pkt(os.rb, os.b)');
  check('directory list: saves/ in OPFS lists slot1.bin', d && d.kind === 3 && d.status === 0 && d.text.split('\n').includes('slot1.bin'), JSON.stringify(d?.text));
  await js('(() => { const [a, l] = os.rb.str_in(""); return os.rb.call("p_dir", 6, a, l); })()');
  const root = await until('os.pkt(os.rb, os.b)');
  check('directory list: the OPFS root lists saves/ as a directory', root && root.status === 0 && root.text.split('\n').includes('saves/'), JSON.stringify(root?.text));
}
// ---- save dialog, download path: the file lands in the download directory
{
  await js(`(() => { const d = Uint8Array.from({ length: 500 }, (_, i) => (i * 11) & 255); const p = os.rb.alloc(500); os.rb.put(p, d);
    const [a, l] = os.rb.str_in("export.bin"); return os.rb.call("p_save", 20, a, l, p, 500n); })()`, true);
  const pk = await until('os.pkt(os.rb, os.b)');
  const bytes = await downloaded('export.bin');
  check('save dialog (download path): KIND_SAVE_AS status 0 and export.bin downloaded with the same 500 bytes',
    pk?.kind === 5 && pk?.status === 0 && bytes && bytes.length === 500 && bytes.every((v, i) => v === ((i * 11) & 255)), `packet ${JSON.stringify(pk && { k: pk.kind, s: pk.status })}, file ${bytes?.length}`);
}
// ---- DOWNLOAD_ROUNDS=N (#427): N more saves; each read twice, as the check did before (the name polled every 50 ms
// and read when it shows up) and as it does now (after downloadProgress completed); how often each read was wrong
const rounds = Number(process.env.DOWNLOAD_ROUNDS || 0);
const size = Number(process.env.DOWNLOAD_BYTES || 500); // DOWNLOAD_BYTES: a larger save takes Chrome longer to write
if (rounds) {
  const want = (b) => b && b.length === size && b.every((v, i) => v === ((i * 11) & 255));
  let oldBad = 0, newBad = 0, early = 0;
  const sizes = {};
  for (let i = 0; i < rounds; i++) {
    const name = `round${i}.bin`;
    await js(`(() => { const d = Uint8Array.from({ length: ${size} }, (_, i) => (i * 11) & 255); const p = os.rb.alloc(${size}); os.rb.put(p, d);
      const [a, l] = os.rb.str_in(${JSON.stringify(name)}); return os.rb.call("p_save", 20, a, l, p, ${size}n); })()`, true);
    await until('os.pkt(os.rb, os.b)');
    let file = null;
    // the old read, polled every 5 ms instead of 50 so that a short-lived state is seen more often
    for (let t = 0; t < 3000 && !file; t += 5) { file = readdirSync(work).find((f) => f === name) ?? null; if (!file) await sleep(5); }
    const first = file ? readFileSync(join(work, file)) : null;
    if (downloads.get(name)?.state === 'inProgress') early++;
    sizes[first?.length ?? 'none'] = (sizes[first?.length ?? 'none'] ?? 0) + 1;
    oldBad += want(first) ? 0 : 1;
    const after = await downloaded(name);
    newBad += want(after) ? 0 : 1;
    await sleep(Number(process.env.DOWNLOAD_GAP_MS ?? 1100)); // Chrome drops a page's 11th download in a row without a pause
    if (!want(first) || !want(after)) console.error(`download probe round ${i}: first ${first?.length ?? 'none'}, after ${after?.length ?? 'none'}, event ${JSON.stringify(downloads.get(name) ?? null)}, dir ${JSON.stringify(readdirSync(work).filter((f) => !f.startsWith('round') || f.startsWith(`round${i}`)))}`);
  }
  console.error(`download probe: ${rounds} saves; read when the name shows up: ${oldBad} not ${size} bytes (sizes ${JSON.stringify(sizes)}, ${early} still in progress); read after completed: ${newBad}`);
  check(`download probe: ${rounds} saves read after Browser.downloadProgress completed, all ${size} bytes`, newBad === 0,
    `before the fix's read: ${oldBad} / ${rounds} wrong, sizes ${JSON.stringify(sizes)}`);
}
// ---- open dialog, <input type=file> path: the chooser is intercepted and answered with a file
{
  const picked = join(work, 'level 1.txt');
  writeFileSync(picked, 'hello 中文 level');
  await page.send('Page.setInterceptFileChooserDialog', { enabled: true });
  page.on('Page.fileChooserOpened', (p) => { page.send('DOM.setFileInputFiles', { files: [picked], backendNodeId: p.backendNodeId }); });
  const rc = await js('(() => { const [a, l] = os.rb.str_in(".txt"); return os.rb.call("p_open", 10, a, l); })()', true);
  const pk = await until('os.pkt(os.rb, os.b)');
  let name = '', body = '';
  if (pk && pk.status === 0) {
    const n = pk.payload[0] | (pk.payload[1] << 8);
    name = new TextDecoder().decode(Uint8Array.from(pk.payload.slice(2, 2 + n)));
    body = new TextDecoder().decode(Uint8Array.from(pk.payload.slice(2 + n)));
  }
  check('open dialog (<input type=file> path): the picked file comes back with its name and bytes', rc === 0 && pk?.kind === 4 && name === 'level 1.txt' && body === 'hello 中文 level', `rc ${rc}, ${JSON.stringify(pk && { k: pk.kind, s: pk.status })}, ${name}, ${body}`);
}
// ---- text input: a ui/ text field over a real <textarea>, with Chrome's IME composition events
{
  await js('window.f = os.rb.call("p_tf_new"); window.fr = (x = 300, y = 600, d = 0) => os.rb.call("p_tf_frame", f, x, y, d)');
  await js('fr(30, 50, 0); fr(30, 50, 1); fr(30, 50, 0)');
  const ta = await js('(() => { const e = os.ti.element; return e && { focused: document.activeElement === e, left: e.style.left, top: e.style.top, height: e.style.height }; })()');
  check('a click on the field opens text input: a focused <textarea> at the caret (24, 40, 32 tall)', ta && ta.focused && ta.left === '24px' && ta.top === '40px' && ta.height === '32px', JSON.stringify(ta));
  const shown = () => js('os.out(os.rb, "p_tf_shown", f)');
  const text = () => js('os.out(os.rb, "p_tf_text", f)');
  // zhuyin
  await page.send('Input.imeSetComposition', { text: 'ㄓ', selectionStart: 1, selectionEnd: 1 });
  await js('fr()');
  const s1 = await shown(), t1 = await text();
  await page.send('Input.imeSetComposition', { text: 'ㄓㄨㄥ', selectionStart: 3, selectionEnd: 3 });
  await js('fr()');
  const s2 = await shown();
  check('zhuyin: composition ㄓ then ㄓㄨㄥ is drawn in the field, the value stays empty', s1 === 'ㄓ' && t1 === '' && s2 === 'ㄓㄨㄥ', `${s1} / ${t1} / ${s2}`);
  await page.send('Input.insertText', { text: '中' });
  await js('fr()');
  const t2 = await text(), s3 = await shown();
  check('zhuyin: the commit 中 becomes the value, no composition left', t2 === '中' && s3 === '中', `${t2} / ${s3}`);
  const left1 = await js('parseFloat(os.ti.element.style.left)');
  check('the <textarea> (the candidate window\'s anchor) moved right with the caret', left1 > 24, `left ${left1}`);
  // pinyin
  await page.send('Input.imeSetComposition', { text: 'wen', selectionStart: 3, selectionEnd: 3 });
  await js('fr()');
  const s4 = await shown();
  await page.send('Input.insertText', { text: '文' });
  await js('fr()');
  const t3 = await text();
  check('pinyin: composition wen after 中, then the commit 文: value 中文', s4 === '中wen' && t3 === '中文', `${s4} / ${t3}`);
  // a composition cancelled with an empty string
  await page.send('Input.imeSetComposition', { text: 'x', selectionStart: 1, selectionEnd: 1 });
  await js('fr()');
  await page.send('Input.imeSetComposition', { text: '', selectionStart: 0, selectionEnd: 0 });
  await js('fr()');
  const t4 = await text(), s5 = await shown();
  check('a composition cancelled with an empty string leaves the value 中文', t4 === '中文' && s5 === '中文', `${t4} / ${s5}`);
  // plain typing, no IME
  await page.send('Input.insertText', { text: 'ab' });
  await js('fr()');
  check('plain typing (insertText without composition) is a commit: 中文ab', (await text()) === '中文ab', await text());
  await js('fr(500, 500, 1); fr()');
  const gone = await js('os.ti.element === null && os.b.status.textActive === false');
  check('focus leaves the field: the <textarea> is removed (os_text_input_end)', gone);
}
console.log(JSON.stringify({ checks }));
done(0);
