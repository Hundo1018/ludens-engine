# tier: integration
"""Voice-over and lip sync (ludens-engine #166): game/voice.mojo with tests/data/voice/shop.lvo and game/captions.mojo.

- The bank loads: three lines in two languages; bad rows are refused with the line number.
- Viseme timing: at 60 ticks a second, every tick that falls in a mark past its crossfade has that mark's viseme as the
  heaviest weight; the largest gap between a mark's start and the first tick it leads is measured (tolerance: one
  tick plus the 40 ms crossfade).
- Weights sum to 1 on every tick.
- Subtitles: the caption is up exactly while the clip plays, to the tick, for both languages.
- A line with no clip plays as text only for its timed duration and is listed once in `missing`.
`pixi run -e wasm test-voice`."""
from game.captions import Captions
from game.voice import N_VISEMES, VoiceBank, VoicePlayer, viseme_of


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


def _bank() raises -> VoiceBank:
    var b = VoiceBank()
    b.load(open("tests/data/voice/shop.lvo", "r").read())
    return b^


def main() raises:
    var c = Check()
    var bank = _bank()
    c.ok(len(bank.lines) == 3 and len(bank.lines[0].marks) == 12, "three lines, twelve marks on the first")
    c.ok(viseme_of("EH1") == 11 and viseme_of("M") == 1 and viseme_of("aa") == 10 and viseme_of("QQ") is None, "phonemes and viseme names map")
    var errs = 0
    for bad in ["line a en c 100\n", "ludens-vo 1\nmark 0 10 sil\n", "ludens-vo 1\nline a en c 100\nmark 50 40 sil\n",
                "ludens-vo 1\nline a en c 100\nmark 0 200 sil\n", "ludens-vo 1\nline a en c 100\nmark 0 10 XYZ\n",
                "ludens-vo 1\nline a en c 100\nline a en c 100\n"]:
        var bb = VoiceBank()
        try:
            bb.load(bad)
        except:
            errs += 1
    c.ok(errs == 6, "six bad files refused, got " + String(errs))
    # timing and subtitles
    for lang in ["en", "zh-TW"]:
        var p = VoicePlayer(_bank())
        var cap = Captions()
        var clip = p.play("dlg.shop.welcome", lang, "Merchant", "Welcome, traveller.", cap)
        var li = p.bank.find("dlg.shop.welcome", lang).value()
        var marks = p.bank.lines[li].marks.copy()
        var wrong = 0
        var sum_bad = 0
        var sync_bad = 0
        var first_tick = List[Int](length=len(marks), fill=-1)
        var t = 0
        while t < 200:
            var now = p.now_ms()
            var w = p.weights()
            var s: Float32 = 0
            var best = 0
            for v in range(N_VISEMES):
                s += w[v]
                if w[v] > w[best]:
                    best = v
            if abs(s - 1) > 1e-6:
                sum_bad += 1
            for m in range(len(marks)):
                if now >= marks[m].start_ms and now < marks[m].end_ms:
                    if now >= marks[m].start_ms + 40 and best != marks[m].viseme:
                        wrong += 1
                    if first_tick[m] < 0 and best == marks[m].viseme:
                        first_tick[m] = now
            if (cap.count() > 0) != p.playing():
                sync_bad += 1
            p.tick(cap)
            cap.update(Float32(1000.0 / 60.0))
            t += 1
        var worst = 0
        for m in range(len(marks)):
            if first_tick[m] >= 0:
                worst = max(worst, first_tick[m] - marks[m].start_ms)
        print("voice:", lang, "clip", clip, ": wrong viseme ticks", wrong, ", worst lead delay", worst, "ms, caption out of sync ticks", sync_bad)
        c.ok(wrong == 0, lang + ": the mark's viseme leads after the crossfade on every tick")
        c.ok(worst <= 40 + 17, lang + ": every mark leads within one tick plus the crossfade, worst " + String(worst) + " ms")
        c.ok(sum_bad == 0, lang + ": weights sum to 1")
        c.ok(sync_bad == 0, lang + ": the subtitle is up exactly while the clip plays")
    # fallback
    var p = VoicePlayer(_bank())
    var cap = Captions()
    var text = "Have you heard about the war in the north?"
    var clip = p.play("dlg.shop.war", "en", "Merchant", text, cap)
    var ticks = 0
    while p.playing() and ticks < 10000:
        p.tick(cap)
        cap.update(Float32(1000.0 / 60.0))
        ticks += 1
    _ = p.play("dlg.shop.war", "en", "Merchant", text, cap)
    _ = p.play("dlg.shop.welcome", "fr", "Merchant", "Bienvenue", cap)
    print("voice: text only:", text.byte_length(), "characters at 15 a second ->", p.fallback_ms(text), "ms,", ticks, "ticks; missing", len(p.missing))
    c.ok(clip == "" and p.fallback_ms(text) == 2800 and ticks == 168, "no clip: text only for 2800 ms (168 ticks)")
    c.ok(len(p.missing) == 2 and p.missing[0] == "dlg.shop.war en" and p.missing[1] == "dlg.shop.welcome fr", "each missing line listed once")
    print("voice: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("voice: " + String(c.failed) + " checks failed")
