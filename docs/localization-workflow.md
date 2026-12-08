# Localization workflow: PO files, translators, CI checks

Issue #158. Code: `scripts/loc.py`. String tables at run time are #116 (`ui/loc.mojo`). The demo game's tables live in
`game/data/strings/` (`en.po`, `zh-TW.po`, `doc.txt`) and `game/demo_strings.mojo` is generated from them (`lint`
step `gen-strings`).

## Why PO

gettext PO carries everything the issue asks for without extensions: a key (`msgctxt`), the source text (`msgid`), plural
forms in the language's order (`msgid_plural`, `msgstr[i]`, `Plural-Forms`), comments for translators (`#.`), references
such as screenshots (`#:`), and the previous source text of a changed string (`#, fuzzy` with `#| msgid`). Every
translation tool and service reads it. XLIFF 2 would need custom attributes for the character limit and the box.

## Files

`<dir>/<locale>.po`, one per locale; `en` is the source unless `--source` says otherwise.

```
#. Banner in the middle of the screen while the game is paused
#. max_len: 10
#. box: 240 32
#: shots/hud.paused.png
msgctxt "hud.paused"
msgid "PAUSED"
msgstr "PAUSED"
```

`max_len` is in code points; `box: W S` is the width in pixels the text must fit at font size `S` pixels. A translation's
`msgid` is the source text the translator saw: when the source changes, the translation is stale.

## Commands

| step | command | what it does |
|---|---|---|
| hand out | `python3 scripts/loc.py export game/data/strings --locale de -o de.po --shots shots/` | every key with its source, context, limits, screenshot (`<shots>/<key>.png` when it exists); kept translations filled in; stale ones marked fuzzy with the old source in `#|` |
| take back | `python3 scripts/loc.py import game/data/strings --locale de de.po` | refuses translations whose `{...}` placeholders or `[...]` markup tags differ from the source, with the wrong number of plural forms for the language, of a source text that changed since export, or for unknown keys; then writes `de.po` |
| CI | `python3 scripts/loc.py check game/data/strings --font assets/fonts/NotoSansTC-Regular-24.lfont --strict` | per language: translated / missing / stale counts; errors for stale, broken placeholders or markup, texts over `max_len`, texts wider than their box measured with the font's advances, and the pseudo-locale's texts wider than their box; `--strict` also fails on missing |
| pseudo-locale | `python3 scripts/loc.py pseudo game/data/strings -o qps-ploc.po` | the same transform as `ui/loc.mojo` `set_pseudo` (accents, brackets, 40 % longer) as a file; at run time the pseudo-locale is the `UiEnv.pseudo` flag |
| game code | `python3 scripts/loc.py gen game/data/strings --func demo_localizer -o game/demo_strings.mojo` | a `Localizer` with one `StringTable` per locale, source first |

`{n}` is measured as `000` in the box check. Markup tags are those of `docs/rich-text.md`.

## Measured

`python3 scripts/loc.py --selftest`: a Russian round trip with three plural forms imports cleanly; a wrong placeholder,
a missing plural form and dropped markup are each refused; changing an English source makes the Russian entry stale
and the next export marks it fuzzy with the old text. On the demo tables with the Noto Sans TC atlas:
`PAUSED` is 122.7 px at 32 px, `暫停` 64.0 px, the pseudo-locale's `[PÅÜSÉÐ~~~]` 198.7 px, all inside the 240 px box;
`demo_mode` 69 / 69 with the generated `game/demo_strings.mojo`.
