# Lines with markup, variables and a typewriter reveal

Issue #167. Code: `game/rich_text.mojo`. Test: `tests/rich_text.mojo` (`pixi run -e wasm test-rich-text`).

Markup lives in the string table text (ui/loc.mojo), so translators keep it as tags:

| markup | meaning |
|---|---|
| `[em]...[/em]` | the style's emphasis colour |
| `[color=#rrggbb]...[/color]` | a colour |
| `[size=1.5]...[/size]` | a size factor; a line's baseline follows its largest size |
| `[wave]...[/wave]`, `[shake]...[/shake]` | motion; none with `Access.reduce_motion` |
| `[speed=2]...[/speed]` | reveal speed factor |
| `[pause=400]` | the reveal waits 400 ms |
| `{player}` | a variable's text (`Vars.set`) |
| `{n:plural:items.count}` | `Localizer.plural("items.count", n)`, the locale's plural form |
| `{g:select:f=She,m=He,other=They}` | a form chosen by a variable's text |
| `[[`, `{{` | literal `[`, `{` |

```mojo
var v = Vars()
v.set("player", "Ada")
v.set_int("n", coins)
var rt = parse(loc.get("dlg.merchant.greet"), v, loc, style)   # RichText; rt.unknown counts bad tags
var tw = Typewriter()
# each fixed tick:
tw.advance(1000.0 / 60.0)
if pressed_skip: tw.skip()
# in hud():
_ = layout(dl, rt, metrics, style, box, tw.visible(rt), time_s, frame, access.reduce_motion)
```

`layout` wraps at spaces with the font's advances (`FontMetrics`, `GameMode.set_font_metrics`) and appends `DrawList.text`
runs: still glyphs of one colour and size share a run, each moving glyph is its own run. A space takes no reveal time.
An unknown tag, a closing tag with nothing open, or an unknown variable is drawn as written and counted in `unknown`.

In a dialogue box, use `DialogueView.show_rich(speaker, line, rt)` (`docs/dialogue.md`) instead of `Typewriter`: the same
glyph times, plus the advance button, auto play, skipping read lines and the backlog.

`markup_problems(source, translation)` lists tags and variables a translation lost or added (any order; values count,
so `[pause=400]` must stay 400); the localization checks (#158) use it.

Measured (`tests/rich_text.mojo`, 31 checks): at 40 characters a second, `ab cd[pause=400]e[speed=2]fg[/speed]h`
reveals at 0, 25, 50, 50, 75, 500, 525, 537.5 and 550 ms; mixed sizes share one baseline; reduced motion gives zero
offsets for every wave and shake glyph.
