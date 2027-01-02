# tier: integration
"""The dialogue writing format and its importers (ludens-engine #161): game/dialogue_text.mojo, scripts/dialogue_import.py.

- Parsing: sections, speakers, automatic and explicit keys, continue steps, conditions (`>` and `<=` become `>=` / `<`
  with value + 1), effects, `var` starting values, errors with the line number.
- Round trip: `parse(write(parse(x)))` is `parse(x)` for a hand-written script and for every imported sample.
- Recorded paths: each `tests/data/dialogue/<name>_<kind>.<n>.path` lists the lines the original runtime showed for a
  sequence of choices (Ink: inkjs 2.4.0, Yarn: bondage 4.2.4, Twine: Harlowe 3.3.9 in Chromium, all recorded by
  scripts/dialogue_paths.mjs). The imported `.ldlg` is played with the same
  choices on ludens-core's `DialogueGraph` and must show the same lines.
`pixi run -e wasm test-dialogue`."""
from gameplay.dialogue import FlagTest, FlagWrite
from gameplay.flow import Flags
from game.dialogue_text import CONTINUE_KEY, DialogueScript, parse, same, write
from gameplay.loc_keys import loc_id

comptime SAMPLE = """
# the merchant
var gold = 12
=== greet
merchant: Welcome, traveller.
merchant: Need anything? #shop.ask
* Buy a sword ? gold > 9 ~ gold += -10 -> bought
* Haggle ? gold <= 5 -> END
* Ask about the war #shop.war -> war
* Leave -> END
=== bought
merchant: A [em]fine[/em] choice.
~ sold = 1
-> END
=== war
Dark times.
merchant: The pass is closed.
"""


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def test_parse(mut c: Check) raises:
    var flags = Flags()
    var s = parse(SAMPLE, "dlg.shop", flags)
    ref g = s.graph
    c.ok(len(g.nodes) == 5, "five lines, five nodes: got " + String(len(g.nodes)))
    c.ok(s.start_of("greet") == 0 and s.start_of("bought") == 2 and s.start_of("war") == 3, "sections start at their first line")
    c.ok(s.key_of(g.nodes[0].line) == "dlg.shop.greet.1" and s.key_of(g.nodes[1].line) == "shop.ask", "automatic and explicit line keys")
    c.ok(s.key_of(g.nodes[3].speaker) == "speaker.narrator" and s.text_of(g.nodes[3].line) == "Dark times.", "a line without a speaker is the narrator's")
    c.ok(g.nodes[0].count == 1 and s.key_of(g.choices[g.nodes[0].first].text) == CONTINUE_KEY and g.choices[g.nodes[0].first].next == 1, "line 1 continues to line 2")
    var buy = g.choices[g.nodes[1].first]
    c.ok(buy.cmp == FlagTest.ge and buy.cmp_value == 10 and buy.eff == FlagWrite.add and buy.eff_value == -10 and buy.next == 2, "gold > 9 is gold >= 10; += -10; to 'bought'")
    var haggle = g.choices[g.nodes[1].first + 1]
    c.ok(haggle.cmp == FlagTest.lt and haggle.cmp_value == 6 and haggle.next == -1, "gold <= 5 is gold < 6; END")
    c.ok(s.key_of(g.choices[g.nodes[1].first].text) == "shop.ask.c1" and s.key_of(g.choices[g.nodes[1].first + 2].text) == "shop.war", "choice keys: line key + .cN, or explicit")
    var step = g.choices[g.nodes[2].first]
    c.ok(g.nodes[2].count == 1 and step.eff == FlagWrite.set and step.eff_value == 1 and step.next == -1, "'~ sold = 1' then '-> END' is one step")
    c.ok(flags.get(flags.find("gold").value()) == 12 and flags.find("sold") is not None, "var gold = 12; sold declared")
    c.ok(s.text_of(g.nodes[2].line) == "A [em]fine[/em] choice.", "markup stays in the source text")
    c.ok(g.nodes[4].count == 0, "the last line of a section ends")
    var war_ctx = String()
    for i in range(len(s.texts)):
        if s.texts[i].key == "dlg.shop.war.2":
            war_ctx = s.texts[i].context
    c.ok(war_ctx == "speaker merchant, section war", "a context for translators: " + war_ctx)


def _err(src: String) -> String:
    var flags = Flags()
    try:
        _ = parse(src, "x", flags)
    except e:
        return String(e)
    return String()


def test_errors(mut c: Check):
    c.ok(_err("=== a\nhi\n* go -> nowhere\n").startswith("dialogue line 3: no section 'nowhere'"), "unknown target, with its line")
    c.ok(_err("* go -> END\n").startswith("dialogue line 1:"), "text before a section")
    c.ok(_err("=== a\n* go -> END\n").startswith("dialogue line 2: a choice needs a line"), "a choice with no line above")
    c.ok(_err("=== a\nhi #k.x\nho #k.x\n").startswith("dialogue line 3: key k.x already has another text"), "one key, two texts")
    c.ok(_err("=== a\nhi\n* go ? gold >> 3 -> END\n").startswith("dialogue line 3:"), "a bad condition")
    c.ok(_err("=== a\n=== a\n").startswith("dialogue line 2: section a twice"), "a section twice")
    c.ok(_err("=== a\nhi\n-> END\n* go -> END\n").startswith("dialogue line 4:"), "steps and choices on one line")


def _round(mut c: Check, src: String, label: String) raises:
    var f1 = Flags()
    var a = parse(src, "dlg", f1)
    var f2 = Flags()
    var b = parse(write(a), "dlg", f2)
    c.ok(same(a, b), "round trip: " + label)
    c.ok(write(b) == write(a), "write is stable: " + label)


def _play(s: DialogueScript, mut flags: Flags, start: String, picks: List[Int]) raises -> List[String]:
    var out = List[String]()
    var st = s.graph.start(s.start_of(start).value())
    var used = 0
    var turns = 0
    while not st.done and turns < 1000:
        turns += 1
        out.append(s.text_of(s.graph.nodes[st.node].line))
        var av = s.graph.available(st, flags)
        if len(av) == 0:
            break
        if loc_id(CONTINUE_KEY) == s.graph.choices[av[0]].text:
            s.graph.choose(st, flags, av[0])
            continue
        if used >= len(picks):
            break
        s.graph.choose(st, flags, av[picks[used]])
        used += 1
    return out^


def test_paths(mut c: Check) raises:
    var names = ["shop_ink.1", "shop_ink.2", "shop_ink.3", "shop_yarn.1", "shop_yarn.2", "shop_yarn.3", "gate_twee.1", "gate_twee.2", "gate_twee.3", "vault_twee.1", "vault_twee.2", "vault_twee.3", "vault_twee.4"]
    for n in names:
        var path = open("tests/data/dialogue/" + n + ".path", "r").read()
        var stem = String(List(n.split("."))[0])
        var src = open("tests/data/dialogue/" + stem + ".ldlg", "r").read()
        var lines = List[String]()
        for l in path.split("\n"):
            lines.append(String(l))
        var start = String(lines[0][byte=6:])
        var picks = List[Int]()
        for p in lines[1].split(" ")[1:]:
            if String(p).byte_length() > 0:
                picks.append(Int(String(p)))
        var want = List[String]()
        for i in range(2, len(lines)):
            if lines[i].byte_length() > 0:
                want.append(lines[i])
        var flags = Flags()
        var s = parse(src, "dlg." + stem, flags)
        var got = _play(s, flags, start, picks)
        var same_lines = got == want
        if not same_lines:
            print("    ", n, "got:")
            for g in got:
                print("      ", g)
        c.ok(same_lines, "path " + n + ": " + String(len(want)) + " lines as recorded")
        _round(c, src, stem)


def main() raises:
    var c = Check()
    test_parse(c)
    test_errors(c)
    _round(c, SAMPLE, "sample")
    test_paths(c)
    print("dialogue: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("dialogue: " + String(c.failed) + " checks failed")
