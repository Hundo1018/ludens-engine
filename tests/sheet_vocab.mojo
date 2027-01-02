"""The event sheet's table of words (game/sheet_vocab.mojo, #485), row by row: the example parses, one argument fewer or more
is refused with the row's own words, the editor's fields and sentence use every argument, and the icon exists.
`pixi run -e wasm test-editor`."""
from editor.line_fields import LineFieldKind, line_fields
from editor.sheet_words import action_words, condition_words, line_icon, template_name
from game.eventsheet import Sheet
from game.sheet_vocab import ACTIONS, CONDITIONS, Word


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


def parse_error(line: String) -> String:
    """What the parser says of an event with this one line beside a good one; empty: it parses. Bodies are written `@0` as
    the editor writes them; the parser gets handles, the way a game binds a sheet."""
    var other = String("do add n 1") if line.startswith("when") else String("when tick_mod 1")
    try:
        _ = Sheet.parse("machine m\n  state idle\n  state run\nevent 1\n  " + (line + "\n  " + other if line.startswith("when") else other + "\n  " + line).replace("@", "") + "\n")
    except e:
        return String(e)
    return String()


def check_row[K: Equatable & ImplicitlyCopyable & Deinitable](mut c: Check, w: Word[K], start: String, icons: String) raises:
    var word = String(w.word)
    # the two words that name a machine have no example to add: a list cannot know the sheet's machines
    var example = String(w.example) if w.example.byte_length() > 0 else word + " m idle"
    var line = start + " " + example
    var parts = List(example.split(" "))
    c.ok(parts[0] == word, word + ": the example starts with the word")
    c.ok(len(parts) == w.args() + 1, word + ": the example has as many arguments as the fields")
    c.ok(parse_error(line) == "", word + ": the example parses, got: " + parse_error(line))
    var needs = word + " needs " + String(w.needs)
    c.ok(needs in parse_error(line + " extra"), word + ": one argument too many is refused, got: " + parse_error(line + " extra"))
    var last = example.rfind(" ").or_else(0)
    c.ok(needs in parse_error(start + " " + String(example[byte=:last])), word + ": one argument too few is refused")
    c.ok(needs in parse_error(start + " " + word), word + ": no argument at all is refused")

    var fields = line_fields(line)
    c.ok(len(fields) == w.args(), word + ": a field for each argument")
    for i in range(min(len(fields), w.args())):
        c.ok(fields[i].text(line) == parts[i + 1], word + ": field " + String(i + 1) + " is the argument")
    var wrong = line_fields(line + " extra")
    c.ok(len(wrong) == 1 and wrong[0].kind == LineFieldKind.whole, word + ": a line with too many arguments is one field, itself")

    var says = condition_words(example) if start == "when" else action_words(example)
    c.ok("{" not in says and "}" not in says, word + ": every mark of the sentence is filled in, got: " + says)
    for at in range(1, 10):  # a sentence may leave an argument out (a box's size), never name one that is not there
        if ("{" + String(at)) in String(w.says):
            c.ok(at <= w.args(), word + ": the sentence asks for argument " + String(at))
    c.ok(template_name(example) == String(w.name), word + ": named " + template_name(example))
    c.ok(line_icon(line) == String(w.icon), word + ": its icon")
    c.ok("\n  " + String(w.icon) + ": " in icons, word + ": icons.mjs has " + String(w.icon))


def main() raises:
    var c = Check()
    var icons: String
    with open("editor/web/icons.mjs", "r") as f:
        icons = f.read()
    var seen = List[String]()
    for w in materialize[CONDITIONS]():
        check_row(c, w, "when", icons)
        c.ok(String(w.word) not in seen, String(w.word) + ": one row")
        seen.append(String(w.word))
    seen.clear()
    for w in materialize[ACTIONS]():
        check_row(c, w, "do", icons)
        c.ok(String(w.word) not in seen, String(w.word) + ": one row")
        seen.append(String(w.word))
    # a word of the other list, of neither, and words that differ in case or by a prefix
    for line in ["when add n 1", "when Key fire", "when tick 3", "when"]:
        c.ok(parse_error(line) != "", "refused: " + String(line))
    for line in ["do tick_mod 3", "do spawn b", "do ADD n 1", "do"]:
        c.ok(parse_error(line) != "", "refused: " + String(line))
    c.ok("tick_mod, var, exists, below, on, key, pressed, touching, in)" in parse_error("when nope"), "an unknown condition lists the known ones")
    c.ok("add, set, velocity, impulse, remove, emit, spawn_box, spawn_sphere, sound, scene, enter)" in parse_error("do nope"), "an unknown action lists the known ones")
    print("sheet_vocab:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("sheet_vocab failed")
