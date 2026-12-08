# Voice-over and lip sync

ludens-engine #166. Each dialogue line key can have a voice clip per language, with timing marks; the mouth follows
the marks as visemes, the subtitle shows exactly while the clip plays, and a line with no clip falls back to text for
a timed duration and is reported. Test: `pixi run -e wasm test-voice` (`tests/voice.mojo`, 13 checks, plus the import
tool's self-test and the report on `tests/data/voice/`).

## Timing files

`.lvo`, one per language or per scene:

```
ludens-vo 1
line dlg.shop.welcome en vo/en/shop_welcome.lsound 1500
mark 0 100 sil
mark 100 250 W
mark 250 400 EH1
```

`line KEY LANG CLIP MS`, then `mark START_MS END_MS PHONEME` rows in order, inside the clip. A phoneme is ARPAbet (the
stress digit is dropped) or a viseme name. Loading refuses a mark out of order or past the clip, an unknown phoneme
and a line twice, naming the row.

## Where marks come from

Chosen 2026-12-08:

| tool | licence | output | import |
|---|---|---|---|
| Montreal Forced Aligner | MIT | Praat TextGrid with a phone tier (ARPAbet) | `python3 scripts/vo_import.py textgrid FILE.TextGrid --key K --lang en --clip PATH >> en.lvo` |
| Rhubarb Lip Sync | MIT | JSON mouth cues A-H, X | `python3 scripts/vo_import.py rhubarb FILE.json --key K --lang en --clip PATH >> en.lvo` |
| by hand | | | write the `mark` rows |

The aligners run on a recording once; the `.lvo` rows are committed. CI does not run them.

## Visemes

15 visemes, the Oculus / Meta set most face rigs ship blend shapes for: `sil PP FF TH DD kk CH SS nn RR aa E ih oh
ou` (`viseme_names()`; `viseme_of(phoneme)` maps ARPAbet to them). `VoicePlayer.weights()` returns one weight per
viseme, summing to 1, cross-fading into each mark over `blend_ms` (40 ms by default). Driving blend shapes or jaw bones
from the weights is the game's.

## Playing a line

```mojo
var vo = VoicePlayer(bank^)                      # 60 ticks a second
var clip = vo.play(key, lang, speaker, text, captions)   # "" = no clip: text only
# start `clip` on the mixer; then each tick:
vo.tick(captions)
face.set(vo.weights())
```

The clock counts ticks and converts to milliseconds exactly (`ticks * 1000 / 60`), so the same calls give the same
weights everywhere. The subtitle is shown through `Captions.say` with a tag, and `tick` takes it down on the tick the
line ends: Captions' own Float32 timer ran one tick long over a 1.5 s line, which the test caught.

Text only: a line with no clip in the player's language shows for `max(1500 ms, characters / 15 per second)` and is
added once to `missing` ("key lang"). `python3 scripts/vo_import.py check en.lvo --keys keys.txt --lang en` lists, for
CI, every key with no voice (`--strict` fails on any).

## Measured

`tests/data/voice/shop.lvo`, at 60 ticks a second:

| line | wrong viseme ticks (past the crossfade) | worst delay from a mark's start to its viseme leading | subtitle out of sync |
|---|---|---|---|
| en, 1 500 ms, 12 marks | 0 | 33 ms | 0 ticks |
| zh-TW, 1 200 ms, 3 marks | 0 | 33 ms | 0 ticks |

The delay is under one tick plus half the crossfade (the weight passes 0.5 at 20 ms). A 42-character line with no clip
shows for 2 800 ms, 168 ticks. The report on the test keys: 2 of 3 voiced in English, `dlg.shop.war` text only.
