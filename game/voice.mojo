"""Voice-over per dialogue line: the clip for each line key and language, timing marks, lip sync to visemes, subtitles
while the clip plays, and a timed text-only fallback when a clip is missing (ludens-engine #166).

Timing comes from a `.lvo` text file (written by `scripts/vo_import.py` from an aligner's output, or by hand):

    ludens-vo 1
    line dlg.shop.welcome en vo/en/shop_welcome.lsound 1520
    mark 0 120 sil
    mark 120 260 W
    mark 260 400 EH
    ...

A `line` row names the line key, the language, the clip and its length in milliseconds; the `mark` rows after it are
phonemes (ARPAbet, stress digits dropped) or viseme names with their start and end in milliseconds. Phonemes map to
the 15 visemes of the Oculus / Meta set (`viseme_names()`: sil PP FF TH DD kk CH SS nn RR aa E ih oh ou), the set most face
rigs ship blend shapes for; `viseme_of` is the table.

`VoicePlayer.play(key, lang, speaker, text, captions)` starts a line: with a clip, the subtitle shows for the clip's
length (`Captions.say`, #118) and `tick(captions)` advances the clock and takes the subtitle down on the tick the line ends; `weights()` gives one weight per viseme at the current
time, with a crossfade of `blend_ms` into each mark so the mouth does not snap. Without a clip, the line is shown for
`fallback_ms(text)` (a reading speed in characters per second, with a minimum) and the key goes into `missing`, which
CI reports (`scripts/vo_import.py --check`). The same calls give the same weights on every target: the clock is an
integer tick count and the weights are computed from integer milliseconds.

Standard library and game/captions.mojo."""
from game.captions import Captions

comptime N_VISEMES = 15
comptime VO_TAG = "vo:line"  # the caption tag of the voice line on screen
comptime V_SIL = 0


def viseme_names() -> List[String]:
    """The 15 visemes of the Oculus / Meta set, by index."""
    var out = List[String]()
    for n in ["sil", "PP", "FF", "TH", "DD", "kk", "CH", "SS", "nn", "RR", "aa", "E", "ih", "oh", "ou"]:
        out.append(n)
    return out^


def viseme_of(mark: String) -> Optional[Int]:
    """A phoneme (ARPAbet, stress digit allowed) or a viseme name to its viseme index; None if unknown."""
    var p = mark
    if p.byte_length() > 1:
        var last = p[byte = p.byte_length() - 1]
        if last == "0" or last == "1" or last == "2":
            var cut = String(mark[byte = : mark.byte_length() - 1])
            p = cut
    var i = 0
    for v in viseme_names():
        if p == v:
            return i
        i += 1
    if p == "sil" or p == "sp" or p == "" or p == "SIL":
        return 0
    if p == "P" or p == "B" or p == "M":
        return 1
    if p == "F" or p == "V":
        return 2
    if p == "TH" or p == "DH":
        return 3
    if p == "T" or p == "D":
        return 4
    if p == "K" or p == "G" or p == "NG" or p == "HH":
        return 5
    if p == "CH" or p == "JH" or p == "SH" or p == "ZH":
        return 6
    if p == "S" or p == "Z":
        return 7
    if p == "N" or p == "L":
        return 8
    if p == "R" or p == "ER":
        return 9
    if p == "AA" or p == "AE" or p == "AH" or p == "AY" or p == "AW":
        return 10
    if p == "EH" or p == "EY":
        return 11
    if p == "IH" or p == "IY" or p == "Y":
        return 12
    if p == "AO" or p == "OW" or p == "OY":
        return 13
    if p == "UH" or p == "UW" or p == "W":
        return 14
    return None


@fieldwise_init
struct Mark(Copyable, ImplicitlyCopyable, Movable):
    var start_ms: Int
    var end_ms: Int
    var viseme: Int


struct VoLine(Copyable, Movable):
    var key: String
    var lang: String
    var clip: String
    var duration_ms: Int
    var marks: List[Mark]

    def __init__(out self, key: String, lang: String, clip: String, duration_ms: Int):
        self.key = key
        self.lang = lang
        self.clip = clip
        self.duration_ms = duration_ms
        self.marks = List[Mark]()


def _int(s: String, line_no: Int) raises -> Int:
    try:
        return Int(s)
    except:
        raise Error("voice:" + String(line_no) + ": `" + s + "` is not a number")


struct VoiceBank(Movable):
    var lines: List[VoLine]

    def __init__(out self):
        self.lines = List[VoLine]()

    def load(mut self, text: String) raises:
        """Rows of a `.lvo` file; raises on a bad row, marks out of order or past the clip, an unknown phoneme."""
        var line_no = 0
        var seen_header = False
        for raw in text.split("\n"):
            line_no += 1
            var l = String(String(raw).strip())
            if l.byte_length() == 0 or l.startswith("#"):
                continue
            var w = List(l.split())
            if not seen_header:
                if l != "ludens-vo 1":
                    raise Error("voice:" + String(line_no) + ": the first row must be `ludens-vo 1`")
                seen_header = True
                continue
            if w[0] == "line" and len(w) == 5:
                var d = _int(String(w[4]), line_no)
                if d <= 0:
                    raise Error("voice:" + String(line_no) + ": the clip length must be > 0")
                if self.find(String(w[1]), String(w[2])) is not None:
                    raise Error("voice:" + String(line_no) + ": " + String(w[1]) + " " + String(w[2]) + " twice")
                self.lines.append(VoLine(String(w[1]), String(w[2]), String(w[3]), d))
            elif w[0] == "mark" and len(w) == 4:
                if len(self.lines) == 0:
                    raise Error("voice:" + String(line_no) + ": a mark before any line")
                ref ln = self.lines[len(self.lines) - 1]
                var a = _int(String(w[1]), line_no)
                var b = _int(String(w[2]), line_no)
                guard case .some(v) = viseme_of(String(w[3])) else:
                    raise Error("voice:" + String(line_no) + ": unknown phoneme or viseme `" + String(w[3]) + "`")
                var prev_end = ln.marks[len(ln.marks) - 1].end_ms if len(ln.marks) > 0 else 0
                if a < prev_end or b <= a or b > ln.duration_ms:
                    raise Error("voice:" + String(line_no) + ": mark " + String(a) + ".." + String(b) + " out of order or past the clip")
                ln.marks.append(Mark(a, b, v))
            else:
                raise Error("voice:" + String(line_no) + ": expected `line KEY LANG CLIP MS` or `mark START END PHONEME`")

    def find(self, key: String, lang: String) -> Optional[Int]:
        for i in range(len(self.lines)):
            if self.lines[i].key == key and self.lines[i].lang == lang:
                return i
        return None


struct VoicePlayer(Movable):
    var bank: VoiceBank
    var tick_hz: Int  # ticks per second
    var blend_ms: Int
    var chars_per_s: Int
    var min_ms: Int
    var line: Optional[Int]  # in the bank, None = none or a fallback
    var ticks: Int  # since the line started
    var length_ms: Int  # of the line playing (clip or fallback), 0 = nothing
    var missing: List[String]  # "key lang" of each fallback, once

    def __init__(out self, var bank: VoiceBank, tick_hz: Int = 60, blend_ms: Int = 40, chars_per_s: Int = 15, min_ms: Int = 1500):
        self.bank = bank^
        self.tick_hz = tick_hz
        self.blend_ms = blend_ms
        self.chars_per_s = chars_per_s
        self.min_ms = min_ms
        self.line = None
        self.ticks = 0
        self.length_ms = 0
        self.missing = List[String]()

    def fallback_ms(self, text: String) -> Int:
        return max(self.min_ms, text.byte_length() * 1000 // self.chars_per_s)

    def play(mut self, key: String, lang: String, speaker: String, text: String, mut captions: Captions) -> String:
        """Start a line; returns the clip to play ("" = none: text only). The subtitle shows for the line's length."""
        self.line = self.bank.find(key, lang)
        self.ticks = 0
        if case .some(i) = self.line:
            self.length_ms = self.bank.lines[i].duration_ms
            captions.say(speaker, text, self.length_ms + 1000, VO_TAG)  # `tick` takes it down on the exact tick
            return self.bank.lines[i].clip
        self.length_ms = self.fallback_ms(text)
        var tag = key + " " + lang
        var known = False
        for m in self.missing:
            if m == tag:
                known = True
        if not known:
            self.missing.append(tag)
        captions.say(speaker, text, self.length_ms + 1000, VO_TAG)
        return String()

    def now_ms(self) -> Int:
        return self.ticks * 1000 // self.tick_hz  # exact: no drift from a rounded tick length

    def playing(self) -> Bool:
        return self.length_ms > 0 and self.now_ms() < self.length_ms

    def tick(mut self, mut captions: Captions):
        """Advance one tick; the subtitle goes on the tick the line ends (Captions' own float timer would drift by a
        tick over a long line)."""
        if self.length_ms > 0:
            var was = self.playing()
            self.ticks += 1
            if was and not self.playing():
                captions.remove(VO_TAG)

    def stop(mut self):
        self.length_ms = 0
        self.line = None

    def viseme(self) -> Int:
        """The mark's viseme at the current time (silence between marks, after the line, or for a fallback)."""
        if self.line is None or not self.playing():
            return V_SIL
        var t = self.now_ms()
        for m in self.bank.lines[self.line.value()].marks:
            if t >= m.start_ms and t < m.end_ms:
                return m.viseme
        return V_SIL

    def weights(self) -> List[Float32]:
        """One weight per viseme, summing to 1: the current mark's viseme, cross-faded from the previous one over the
        first `blend_ms` of the mark."""
        var w = List[Float32](length=N_VISEMES, fill=0)
        if self.line is None or not self.playing():
            w[V_SIL] = 1
            return w^
        var t = self.now_ms()
        ref marks = self.bank.lines[self.line.value()].marks
        var cur = V_SIL
        var prev = V_SIL
        var since = self.blend_ms
        for i in range(len(marks)):
            if t >= marks[i].start_ms and t < marks[i].end_ms:
                cur = marks[i].viseme
                since = t - marks[i].start_ms
                if i > 0 and marks[i - 1].end_ms == marks[i].start_ms:
                    prev = marks[i - 1].viseme
                break
        if since >= self.blend_ms or prev == cur:
            w[cur] = 1
            return w^
        var k = Float32(since) / Float32(self.blend_ms)
        w[cur] += k
        w[prev] += 1 - k
        return w^
