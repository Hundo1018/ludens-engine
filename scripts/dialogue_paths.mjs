#!/usr/bin/env node
// Record how a story plays in its original runtime, for the importer check (docs/dialogue-format.md):
// the lines shown, in order, for a fixed sequence of choices. tests/dialogue_text.mojo plays the imported .ldlg with the
// same choices and compares the text.
//
//   NODE_PATH=<dir with node_modules> node scripts/dialogue_paths.mjs ink tests/data/dialogue/shop.ink shop 0,0 out.path
//   NODE_PATH=... node scripts/dialogue_paths.mjs yarn tests/data/dialogue/shop.yarn shop 1,0 out.path
//
// Needs the npm packages inkjs (2.4.0: Ink compiler and runtime) and @mnbroatch/bondage (4.2.4: a Yarn 2 runner),
// installed anywhere and found through NODE_PATH. Not needed to run the check: the recorded .path files are committed.
// Choice indices count the choices that are open (Yarn lists closed options too; they are skipped).
// A line "Name: text" is recorded as "text"; the speaker is checked by the importer test, not here.
import { createRequire } from "node:module";
import { readFileSync, writeFileSync } from "node:fs";

const require = createRequire(import.meta.url);
const [kind, src, start, choiceArg, out] = process.argv.slice(2);
if (!kind || !src || !start || choiceArg === undefined || !out) {
  console.error("usage: dialogue_paths.mjs ink|yarn <source> <start section> <choices, comma-separated> <out.path>");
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
} else {
  console.error("dialogue_paths: kind must be ink or yarn");
  process.exit(2);
}
if (used !== choices.length) {
  console.error(`dialogue_paths: the story ended after ${used} of ${choices.length} choices`);
  process.exit(1);
}
writeFileSync(out, `start ${start}\nchoices ${choices.join(" ")}\n${lines.join("\n")}\n`);
console.log(`dialogue_paths: ${out}: ${lines.length} lines, ${used} choices`);
