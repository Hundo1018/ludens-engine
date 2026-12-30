#!/usr/bin/env node
// Record how a story plays in its original runtime, for the importer check (docs/dialogue-format.md):
// the lines shown, in order, for a fixed sequence of choices. tests/dialogue_text.mojo plays the imported .ldlg with the
// same choices and compares the text.
//
//   NODE_PATH=<dir with node_modules> node scripts/dialogue_paths.mjs ink tests/data/dialogue/shop.ink shop 0,0 out.path
//   NODE_PATH=... node scripts/dialogue_paths.mjs yarn tests/data/dialogue/shop.yarn shop 1,0 out.path
//
//   node scripts/dialogue_paths.mjs twine tests/data/dialogue/gate.twee gate 0,0 out.path harlowe-3.3.9/format.js
//
// Twine: the .twee file is put in a story page with the Harlowe story format (Zlib licence; format.js from
// https://github.com/klembot/twinejs public/story-formats/harlowe-3.3.9/) and played in Chromium by clicking its links.
// It needs the npm package playwright and a Chromium. Harlowe hides a closed link, so indices count what the page shows.
//
// Needs the npm packages inkjs (2.4.0: Ink compiler and runtime) and @mnbroatch/bondage (4.2.4: a Yarn 2 runner),
// installed anywhere and found through NODE_PATH. Not needed to run the check: the recorded .path files are committed.
// Choice indices count the choices that are open (Yarn lists closed options too; they are skipped).
// A line "Name: text" is recorded as "text"; the speaker is checked by the importer test, not here.
import { createRequire } from "node:module";
import { readFileSync, writeFileSync } from "node:fs";

const require = createRequire(import.meta.url);
const [kind, src, start, choiceArg, out, format] = process.argv.slice(2);
if (!kind || !src || !start || choiceArg === undefined || !out || (kind === "twine" && !format)) {
  console.error("usage: dialogue_paths.mjs ink|yarn|twine <source> <start section> <choices, comma-separated> <out.path> [Harlowe format.js]");
  process.exit(2);
}
const choices = choiceArg === "" ? [] : choiceArg.split(",").map(Number);
const text = readFileSync(src, "utf8");
const lines = [];
const strip = (s) => s.trim().replace(/^[A-Za-z][A-Za-z0-9_]*:\s+/, "");
let used = 0;

if (kind === "ink") {
  const { Compiler } = require("inkjs/compiler/Compiler");
  const story = new Compiler(text).Compile();
  for (;;) {
    while (story.canContinue) {
      const l = story.Continue().trim();
      if (l) lines.push(strip(l));
    }
    if (story.currentChoices.length === 0 || used >= choices.length) break;
    story.ChooseChoiceIndex(choices[used++]);
  }
} else if (kind === "yarn") {
  const bondage = require("@mnbroatch/bondage");
  const runner = new bondage.Runner();
  runner.load(text);
  const title = { shop: "Shop" }[start] ?? start;
  const gen = runner.run(title);
  let r = gen.next();
  while (!r.done) {
    const v = r.value;
    if (v instanceof bondage.TextResult) {
      lines.push(strip(v.text));
      r = gen.next();
    } else if (v instanceof bondage.OptionsResult) {
      if (used >= choices.length) break;
      const open = v.options.map((o, i) => [o, i]).filter(([o]) => o.isAvailable !== false);
      v.select(open[choices[used++]][1]);
      r = gen.next();
    } else {
      r = gen.next();
    }
  }
  // bondage returns the last line as the generator's return value (done: true)
  if (r.done && r.value instanceof bondage.TextResult) lines.push(strip(r.value.text));
} else if (kind === "twine") {
  const { chromium } = require("playwright");
  const browser = await chromium.launch();
  try {
    const page = await browser.newPage();
    const errors = [];
    page.on("pageerror", (e) => errors.push(String(e)));
    await page.setContent(harlowePage(text, readFileSync(format, "utf8")));
    for (;;) {
      await page.waitForFunction(() => document.querySelectorAll("tw-passage").length === 1);
      const bad = await page.locator("tw-error").allTextContents();
      if (bad.length || errors.length) throw new Error(`Harlowe: ${[...bad, ...errors].join("; ")}`);
      const shown = await page.evaluate(() => {
        const p = document.querySelector("tw-passage").cloneNode(true);
        for (const e of p.querySelectorAll("tw-link, tw-sidebar")) e.remove();
        for (const e of p.querySelectorAll("br, tw-consecutive-br")) e.replaceWith("\n");
        return p.textContent;
      });
      for (const l of shown.split("\n")) if (l.trim()) lines.push(strip(l));
      if (used >= choices.length) break;
      const links = page.locator("tw-passage tw-link");
      const n = await links.count();
      if (choices[used] >= n) break;
      await page.evaluate(() => document.querySelector("tw-passage").setAttribute("data-left", ""));
      await links.nth(choices[used++]).dispatchEvent("click");
      await page.waitForFunction(() => !document.querySelector("tw-passage[data-left]"));
    }
  } finally {
    await browser.close();
  }
} else {
  console.error("dialogue_paths: kind must be ink, yarn or twine");
  process.exit(2);
}
/** A Twine 2 story page: the format's own page with the passages of a Twee 3 text in it. */
function harlowePage(twee, formatJs) {
  let fmt;
  new Function("window", formatJs)({ storyFormat: (f) => { fmt = f; } });
  const esc = (t) => t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  const passages = twee.split(/^:: */m).slice(1).map((b) => {
    const nl = b.indexOf("\n");
    return { name: b.slice(0, nl).replace(/\s*[[{].*$/, "").trim(), body: b.slice(nl + 1).trim() };
  });
  const data = JSON.parse(passages.find((p) => p.name === "StoryData").body);
  const title = passages.find((p) => p.name === "StoryTitle").body;
  const own = passages.filter((p) => !["StoryData", "StoryTitle"].includes(p.name));
  const first = own.findIndex((p) => p.name === data.start) + 1;
  if (first === 0) throw new Error(`no start passage ${data.start}`);
  const html = own.map((p, i) => `<tw-passagedata pid="${i + 1}" name="${esc(p.name)}" tags="">${esc(p.body)}</tw-passagedata>`).join("");
  const story = `<tw-storydata name="${esc(title)}" startnode="${first}" format="Harlowe" format-version="${fmt.version}" options="" hidden>${html}</tw-storydata>`;
  return fmt.source.replace("{{STORY_NAME}}", () => esc(title)).replace("{{STORY_DATA}}", () => story);
}

if (used !== choices.length) {
  console.error(`dialogue_paths: the story ended after ${used} of ${choices.length} choices`);
  process.exit(1);
}
writeFileSync(out, `start ${start}\nchoices ${choices.join(" ")}\n${lines.join("\n")}\n`);
console.log(`dialogue_paths: ${out}: ${lines.length} lines, ${used} choices`);
