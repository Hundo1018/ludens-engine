"""Music and long ambience streamed from compressed files (ludens-engine #142): MP3 and FLAC through miniaudio's decoders.

A clip (`Mixer.add_clip`) is PCM held whole in memory: 4 s of 48 kHz stereo f32 is 1.5 MB. An `AudioStream` decodes only the
frames the current render block needs, from one of two sources:

- a whole file in memory, still compressed (`Mixer.add_stream`);
- a packed file that stays where it is (`Mixer.add_stream_file`): while it plays, the host brings it in pieces of PIECE bytes
  (`asks`, `deliver`; app/game_assets.mojo), and pieces that were played are dropped. Nothing is held while it does not play.

`render` adds `frames` stereo frames, times `gain`, to a bus buffer. miniaudio converts to stereo f32 at the mixer's rate, so a
44.1 kHz file plays in a 48 kHz mixer through its linear resampler.

**No frame is lost to a late piece.** miniaudio takes a read that returns nothing for the end of the file and never reads on. So
`render` decodes only when the bytes the next READ_FRAMES frames can need at most (`Cursor.margin`) are there; otherwise it adds
silence and goes on from the same frame once they are, plus one piece (`waits`, `late_frames` count it).

**Loops.** A second decoder, opened while the first plays, decodes from the file's start up to `loop_start` a few frames per block
and takes over at the end, inside the same block. So a loop plays exactly the frames a whole-file decode has from `loop_start`
on, the resampler's history included; seeking gives neither that nor a bounded read (dr_mp3 seeks by decoding from the start).

**Errors.** A file that is damaged, or gone, stops its stream and leaves `error`; the mixer goes on.

The decoded samples come from miniaudio's C code (dr_flac, dr_mp3 and its resampler), built without FMA on both targets, so
native and wasm64 give the same bits (scripts/audio_stream_same.py); tests/audio_streaming.mojo compares a render with a decode
of the whole file in memory, whatever the block size and the order and delay of the pieces."""
from std.collections import Dict
from std.memory import ArcPointer

from miniaudio import MaLib
from miniaudio.decoder import Decoder
from miniaudio.stream import ReadSeekStream, seek_target

comptime STREAM_CHANNELS = 2
comptime PIECE = 65536  # bytes of one read of a packed file
comptime STREAM_WHOLE_BYTES = 262144  # a packed file up to this size is held whole: pieces would hold as much of it
comptime AHEAD = 4 * PIECE  # read ahead of the playing decoder, past what it needs next
comptime MP3_READ = 65536  # dr_mp3 fills a buffer of this size whenever fewer than 16384 bytes of it are left
comptime FLAC_READ = 4096  # dr_flac its own
comptime READ_FRAMES = 1024  # output frames decoded at a time
comptime MAX_MARGIN = 1 << 20  # a FLAC whose blocks may need more is refused
comptime MAX_NEEDS = 16  # places of a file that opening it may look at (its tags are skipped, not read)
comptime SKIP_RATE = 4  # the next loop's decoder goes this many times as fast as playback to its loop start


struct FilePieces(Movable):
    """The bytes of one file that are in memory: all of it, or the pieces that came."""

    var size: Int
    var end: Int  # where the sound ends, before an MP3's ID3v1 and APE tags; -1: not looked at yet
    var whole: List[UInt8]
    var in_memory: Bool
    var pieces: Dict[Int, List[UInt8]]  # by number: piece k starts at byte k * PIECE
    var asked: Dict[Int, Bool]

    def __init__(out self, var whole: List[UInt8]):
        self.size = len(whole)
        self.end = -1
        self.whole = whole^
        self.in_memory = True
        self.pieces = Dict[Int, List[UInt8]]()
        self.asked = Dict[Int, Bool]()

    def __init__(out self, *, size: Int):
        self.size = size
        self.end = -1
        self.whole = List[UInt8]()
        self.in_memory = False
        self.pieces = Dict[Int, List[UInt8]]()
        self.asked = Dict[Int, Bool]()

    def piece_bytes(self, k: Int) -> Int:
        return min(PIECE, self.size - k * PIECE)

    def has(self, pos: Int, n: Int) -> Bool:
        """Whether every byte of [pos, pos + n) that the file has is here."""
        if self.in_memory or pos >= self.size:
            return True
        for k in range(pos // PIECE, (min(pos + n, self.size) - 1) // PIECE + 1):
            if k not in self.pieces:
                return False
        return True

    def copy_to(self, pos: Int, buffer: Span[UInt8, MutAnyOrigin], n: Int) raises:
        """The `n` bytes at `pos`, which are here, to the front of `buffer`."""
        if self.in_memory:
            for i in range(n):
                buffer[i] = self.whole[pos + i]
            return
        var done = 0
        while done < n:
            var k = (pos + done) // PIECE
            var off = pos + done - k * PIECE
            ref piece = self.pieces[k]
            var m = min(n - done, len(piece) - off)
            for i in range(m):
                buffer[done + i] = piece[off + i]
            done += m

    def byte(self, pos: Int) raises -> Int:
        if pos >= self.size:
            raise Error("the file ends inside its header")
        if self.in_memory:
            return Int(self.whole[pos])
        return Int(self.pieces[pos // PIECE][pos % PIECE])

    def is_at(self, pos: Int, text: String) raises -> Bool:
        """Whether the bytes at `pos`, which are here, are `text`."""
        if pos < 0 or pos + text.byte_length() > self.size:
            return False
        for i in range(text.byte_length()):
            if self.byte(pos + i) != Int(text.as_bytes()[i]):
                return False
        return True

    def u32(self, pos: Int) raises -> Int:
        return self.byte(pos) | (self.byte(pos + 1) << 8) | (self.byte(pos + 2) << 16) | (self.byte(pos + 3) << 24)

    def after_id3(self, pos: Int) raises -> Int:
        """Where what follows the ID3v2 tag at `pos` begins; `pos` itself when there is none."""
        if not self.is_at(pos, "ID3") or pos + 10 > self.size:
            return pos
        var n = 0
        for i in range(6, 10):
            n = (n << 7) | (self.byte(pos + i) & 127)
        return pos + 10 + n

    def find_end(mut self) raises:
        """`end` of an MP3 whose last 160 bytes are here. dr_mp3 takes a tag behind the last frame for a broken frame and drops
        both (26 ms at 44.1 kHz, heard at a loop)."""
        self.end = self.size
        if self.is_at(self.end - 128, "TAG"):
            self.end -= 128
        if self.is_at(self.end - 32, "APETAGEX"):
            var n = self.u32(self.end - 20) + (32 if self.byte(self.end - 9) & 0x80 else 0)  # its items and footer, and a header
            if n >= 32 and n < self.end:
                self.end -= n

    def held_bytes(self) -> Int:
        var n = len(self.whole)
        for p in self.pieces.values():
            n += len(p)
        return n


@fieldwise_init
struct ReadAt(Movable):
    """Where a decoder reads; kept outside of it, because a decoder that fails to open takes its reader along."""

    var pos: Int
    var missing: Int  # where the first read was that wanted bytes that are not here; -1: none
    var wanted: Int  # how many bytes that read wanted


struct PieceReader(ReadSeekStream):
    """A file as miniaudio reads it. A read gives every byte it asks for, up to the end: the decoder gets the same
    reads whatever pieces are here. A read of bytes that are not here is noted and gives none, which is the end to the decoder."""

    var file: ArcPointer[FilePieces]
    var at: ArcPointer[ReadAt]

    def __init__(out self, file: ArcPointer[FilePieces], at: ArcPointer[ReadAt]):
        self.file = file.copy()
        self.at = at.copy()

    def read(mut self, buffer: Span[UInt8, MutAnyOrigin]) raises -> Int:
        var pos = self.at[].pos
        var n = min(len(buffer), self.file[].end - pos)
        if n <= 0:
            return 0
        if self.at[].missing >= 0 or not self.file[].has(pos, n):
            if self.at[].missing < 0:
                self.at[].missing = pos
                self.at[].wanted = n
            return 0
        self.file[].copy_to(pos, buffer, n)
        self.at[].pos = pos + n
        return n

    def seek(mut self, offset: Int64, origin: Int) raises:
        var to = seek_target(origin, offset, self.at[].pos, self.file[].end)
        if to > self.file[].end:
            raise Error("seek past the end")
        self.at[].pos = to


struct Cursor(Movable):
    """One decoder on its way through a file, from the start."""

    var file: ArcPointer[FilePieces]
    var at: ArcPointer[ReadAt]
    var dec: Optional[Decoder]
    var needs: List[Tuple[Int, Int]]  # until it is open: where it has looked, and how many bytes there
    var flac_at: Int  # where "fLaC" is; -1: an MP3
    var margin: Int  # the most bytes READ_FRAMES output frames can need
    var skip: Int  # frames still to decode and drop

    def __init__(out self, file: ArcPointer[FilePieces], skip: Int = 0):
        self.file = file.copy()
        self.at = ArcPointer(ReadAt(0, -1, 0))
        self.dec = None
        self.needs = [(0, 64)]
        self.flac_at = -1
        self.margin = MP3_READ
        self.skip = skip

    def open(mut self, lib: ArcPointer[MaLib], rate: Int) raises -> Bool:
        """True when the decoder is open, False while it waits for bytes. Raises when the file is no MP3 or FLAC.

        miniaudio looks at the file's start, and past its tags. It is tried again from nothing each time a piece it missed has
        come."""
        if self.dec:
            return True
        for n in self.needs:
            if not self.file[].has(n[0], n[1]):
                return False
        if not self._find_sound():
            return False
        self.at[] = ReadAt(0, -1, 0)
        try:
            self.dec = Decoder.from_stream(
                lib, PieceReader(self.file, self.at), channels=UInt32(STREAM_CHANNELS), sample_rate=UInt32(rate)
            )
        except e:
            if self.at[].missing < 0:
                raise Error(String(e))
        if self.at[].missing >= 0:
            self.dec = None
            _ = self._need(self.at[].missing, self.at[].wanted)
            return False
        self.margin = self._margin(rate)
        if self.margin > MAX_MARGIN and not self.file[].in_memory:
            self.dec = None
            raise Error("its FLAC blocks need up to " + String(self.margin) + " bytes at a time, at most " + String(MAX_MARGIN)
                        + " can be read ahead: encode it with a smaller block size")
        return True

    def _need(mut self, pos: Int, n: Int) raises -> Bool:
        """Whether bytes [pos, pos + n) are here; if not, they are asked for."""
        if self.file[].has(pos, n):
            return True
        if len(self.needs) == MAX_NEEDS:
            raise Error("its header is spread over more than " + String(MAX_NEEDS) + " places")
        self.needs.append((pos, n))
        return False

    def _find_sound(mut self) raises -> Bool:
        """Find what the file is behind its ID3v2 tags, and where it ends. False: bytes are missing for that."""
        var p = 0
        while True:
            if not self._need(p, 64):
                return False
            var after = self.file[].after_id3(p)
            if after == p:
                break
            p = after
        self.flac_at = p if self.file[].is_at(p, "fLaC") else -1
        if self.flac_at >= 0:
            self.file[].end = self.file[].size
        elif self.file[].end < 0:
            if not self._need(max(0, self.file[].size - 160), 160):
                return False
            self.file[].find_end()
        return True

    def _margin(self, rate: Int) raises -> Int:
        """An MP3 fills its buffer, and READ_FRAMES frames are a few MP3 frames of at most 1441 bytes. A FLAC decodes whole
        blocks: the bound is every sample of them stored as it is."""
        if self.flac_at < 0:
            return MP3_READ
        ref f = self.file[]
        var p = self.flac_at
        if p + 26 > f.size:
            raise Error("the file ends inside its header")
        var least = max(16, (f.byte(p + 8) << 8) | f.byte(p + 9))
        var most = max(least, (f.byte(p + 10) << 8) | f.byte(p + 11))
        var file_rate = (f.byte(p + 18) << 12) | (f.byte(p + 19) << 4) | (f.byte(p + 20) >> 4)
        var channels = ((f.byte(p + 20) >> 1) & 7) + 1
        var bits = (((f.byte(p + 20) & 1) << 4) | (f.byte(p + 21) >> 4)) + 1
        var wanted = READ_FRAMES * file_rate // rate + 2
        return (wanted + 2 * most) * channels * (bits + 1) // 8 + (wanted // least + 2) * (24 + 8 * channels) + 2 * FLAC_READ

    def ready(self, more: Int = 0) -> Bool:
        """Whether the next READ_FRAMES frames can be decoded without missing a byte (and `more` bytes after them are here)."""
        return Bool(self.dec) and self.file[].has(self.at[].pos, self.margin + more)

    def read(mut self, mut block: List[Float32], frames: Int) raises -> Int:
        """Decode up to READ_FRAMES frames into `block`; fewer than asked for only at the file's end."""
        var got = Int(self.dec.value().read(block, UInt64(min(frames, READ_FRAMES))))
        if self.at[].missing >= 0:
            raise Error("damaged: no sound in " + String(self.margin) + " bytes before byte " + String(self.at[].missing + self.at[].wanted))
        return got

    def skip_some(mut self, mut block: List[Float32], frames: Int) raises -> Bool:
        """Decode and drop up to `frames` of the frames to skip, as far as the bytes are here. False: the file ended first."""
        var left = min(frames, self.skip)
        while left > 0 and self.ready():
            var n = min(left, READ_FRAMES)
            var got = self.read(block, n)
            self.skip -= got
            left -= got
            if got < n:
                return False
        return True

    def wants(self, ahead: Int, mut out: List[Int]):
        """Add the pieces this decoder will read next to `out`, the most urgent first."""
        if self.dec:
            self._add(self.at[].pos, self.margin + ahead, out)
            return
        for n in self.needs:
            self._add(n[0], n[1], out)

    def _add(self, pos: Int, n: Int, mut out: List[Int]):
        var size = self.file[].size
        if pos >= size:
            return
        for k in range(pos // PIECE, (min(pos + n, size) - 1) // PIECE + 1):
            if k not in out:
                out.append(k)


struct AudioStream(Movable):
    var name: String
    var file_name: String  # what the host is asked for; empty: the whole file is in memory
    var lib: ArcPointer[MaLib]
    var rate: Int
    var file: ArcPointer[FilePieces]
    var cur: Cursor
    var next: Optional[Cursor]  # the next pass of a loop
    var length: Int  # frames at the output rate; -1: not known (a file read in pieces)
    var compressed_bytes: Int
    var playing: Bool
    var paused: Bool  # silent, and where it was when it goes on
    var loop: Bool
    var loop_start: Int  # output-rate frame the loop goes back to
    var gain: Float32
    var bus: Int
    var frames_out: Int  # frames rendered since `play`, or since the file's start when played from `at`
    var pass_frames: Int  # frames rendered since `play` or the last loop
    var loops: Int  # how many times the end was reached and the stream went back to `loop_start`
    var waiting: Bool  # silent until more of the file is here
    var waits: Int  # how many times it fell silent for that since `play`, the wait before its first frame aside
    var late_frames: Int  # frames of silence for that since `play`, that first wait included
    var peak_bytes: Int  # the most bytes of the file held at once since `play`
    var error: String  # why it stopped, when the file was at fault
    var block: List[Float32]

    def __init__(out self, lib: ArcPointer[MaLib], name: String, var data: List[UInt8], rate: Int) raises:
        """`data` is a whole MP3 or FLAC file. Raises when miniaudio cannot open it."""
        self = Self(lib, name, String(), ArcPointer(FilePieces(data^)), rate)
        _ = self.cur.open(lib, rate)
        self.length = Int(self.cur.dec.value().length_in_frames())
        self.cur = Cursor(self.file)  # finding the length may have read through it

    def __init__(out self, lib: ArcPointer[MaLib], name: String, file_name: String, size: Int, rate: Int) raises:
        """The packed MP3 or FLAC `file_name`, `size` bytes, read in pieces while it plays. Whether it is one is seen then."""
        if size <= 0:
            raise Error("audio stream `" + name + "`: the file is empty")
        self = Self(lib, name, file_name, ArcPointer(FilePieces(size=size)), rate)

    def __init__(out self, lib: ArcPointer[MaLib], name: String, file_name: String, file: ArcPointer[FilePieces], rate: Int) raises:
        if rate <= 0:
            raise Error("audio stream `" + name + "`: rate must be > 0")
        self.name = name
        self.file_name = file_name
        self.lib = lib
        self.rate = rate
        self.compressed_bytes = file[].size
        self.cur = Cursor(file)
        self.next = None
        self.file = file
        self.length = -1
        self.playing = False
        self.paused = False
        self.loop = False
        self.loop_start = 0
        self.gain = 1.0
        self.bus = 0
        self.frames_out = 0
        self.pass_frames = 0
        self.loops = 0
        self.waiting = False
        self.waits = 0
        self.late_frames = 0
        self.peak_bytes = 0
        self.error = String()
        self.block = List[Float32]()

    def length_frames(self) -> Int:
        """Length at the output rate (miniaudio scales the file's length by the rate ratio); -1 for a file read in pieces."""
        return self.length

    def held_bytes(self) -> Int:
        """Bytes of the file in memory now."""
        return self.file[].held_bytes()

    def play(mut self, bus: Int, gain: Float32 = 1.0, loop: Bool = False, loop_start: Int = 0, at: Int = 0) raises:
        """Start from the first frame (of a file read in pieces: once its first pieces are here), or from output frame `at`, which
        decodes and drops what is before it in the first block."""
        if loop_start < 0:
            raise Error("audio stream `" + self.name + "`: loop_start must be >= 0")
        self.cur = Cursor(self.file, skip=at)
        self.next = None
        if loop:
            self.next = Cursor(self.file, skip=loop_start)
        self.playing = True
        self.paused = False
        self.loop = loop
        self.loop_start = loop_start
        self.gain = gain
        self.bus = bus
        self.frames_out = at
        self.pass_frames = at
        self.loops = 0
        self.waiting = False
        self.waits = 0
        self.late_frames = 0
        self.peak_bytes = self.held_bytes()
        self.error = String()

    def stop(mut self):
        self.playing = False
        self.waiting = False
        self.next = None
        self.cur = Cursor(self.file)
        if not self.file[].in_memory:
            self.file[].pieces.clear()

    def _fail(mut self, why: String):
        self.stop()
        self.error = why

    def asks(mut self) -> List[Int]:
        """The pieces to bring now, the most urgent first, each asked for once; drops those no decoder needs any more."""
        var out = List[Int]()
        if self.file[].in_memory or not self.playing:
            return out^
        var want = List[Int]()
        self.cur.wants(AHEAD, want)
        if self.next:
            self.next.value().wants(PIECE, want)
        var drop = List[Int]()
        for k in self.file[].pieces.keys():
            if k not in want:
                drop.append(k)
        for k in drop:
            _ = self.file[].pieces.pop(k, List[UInt8]())
        for k in want:
            if k not in self.file[].pieces and k not in self.file[].asked:
                self.file[].asked[k] = True
                out.append(k)
        return out^

    def deliver(mut self, piece: Int, ok: Bool, var bytes: List[UInt8]):
        """A piece `asks` named, or that it could not be read: that stops the stream."""
        _ = self.file[].asked.pop(piece, False)
        if not self.playing or piece < 0 or piece * PIECE >= self.file[].size:
            return
        if not ok or len(bytes) != self.file[].piece_bytes(piece):
            self._fail("could not read bytes " + String(piece * PIECE) + " and on of " + self.file_name)
            return
        self.file[].pieces[piece] = bytes^
        self.peak_bytes = max(self.peak_bytes, self.held_bytes())

    def render(mut self, mut out: List[Float32], frames: Int):
        """Add `frames` stereo frames of the stream, times `gain`, to `out` (interleaved, already sized, not cleared)."""
        if not self.playing or self.paused:
            return
        try:
            var done = self._render(out, frames)
            if self.playing:
                self.late_frames += frames - done
                self._prepare_next(frames)
        except e:
            self._fail(String(e))

    def _render(mut self, mut out: List[Float32], frames: Int) raises -> Int:
        var done = 0
        while done < frames:
            # after a wait one piece more than it needs: pieces that only just keep up would stop it again at once
            if not self.cur.open(self.lib, self.rate) or not self.cur.ready(PIECE if self.waiting else 0):
                self._wait()
                break
            if self.cur.skip > 0:  # the loop came round before its decoder got to the loop start
                if not self.cur.skip_some(self.block, self.cur.skip):
                    self.stop()  # the loop start is at or past the end
                    break
                continue
            self.waiting = False
            var n = min(frames - done, READ_FRAMES)
            var got = self.cur.read(self.block, n)
            for i in range(2 * got):
                out[2 * done + i] += self.block[i] * self.gain
            done += got
            self.frames_out += got
            self.pass_frames += got
            if got == n:
                if not self.loop and self.length >= 0 and self.frames_out >= self.length:
                    self.stop()  # at the end exactly: stop now, not on the next block
                    break
                continue
            if not self.loop or self.pass_frames == 0:  # nothing between the loop start and the end: stop instead of spinning
                self.stop()
                break
            var following = self.next.take()
            self.cur = following^
            self.next = Cursor(self.file, skip=self.loop_start)
            self.loops += 1
            self.pass_frames = 0
        return done

    def _wait(mut self):
        if not self.waiting and self.frames_out > 0:
            self.waits += 1
        self.waiting = True

    def _prepare_next(mut self, frames: Int) raises:
        if not self.next:
            return
        ref n = self.next.value()
        if n.open(self.lib, self.rate):
            _ = n.skip_some(self.block, SKIP_RATE * frames)  # an end before the loop start is seen when the loop gets there

    def decode_all(self) raises -> List[Float32]:
        """A whole file in memory decoded in one read by miniaudio's own memory reader: what a render is compared with."""
        var dec = Decoder.from_memory(
            self.lib, self.file[].whole.copy(), channels=UInt32(STREAM_CHANNELS), sample_rate=UInt32(self.rate)
        )
        var out = List[Float32]()
        _ = dec.read(out, UInt64(self.length + 4096))
        return out^
