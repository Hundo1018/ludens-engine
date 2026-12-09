"""Music and long ambience streamed from compressed files (ludens-engine #142): MP3 and FLAC through miniaudio's decoders.

A clip (`Mixer.add_clip`) is PCM held whole in memory: 4 s of 48 kHz stereo f32 is 1.5 MB. An `AudioStream` keeps the
compressed file (tests/data/stream/calm.flac: 124 KB for the same 4 s, calm.mp3: 65 KB) and decodes only the frames the
current render block needs. miniaudio converts to stereo f32 at the mixer's rate, so a 44.1 kHz file plays in a 48 kHz
mixer through miniaudio's linear resampler.

`render` adds `frames` stereo frames, times `gain`, to a bus buffer. At the end of the file a looping stream seeks to
`loop_start` (a frame at the output rate) and goes on reading inside the same block, so a block boundary never adds a
gap. A stream that does not loop stops and reads nothing more.

The decoded samples come from miniaudio's C code (dr_flac, dr_mp3 and its resampler), built without FMA on both targets,
so native and wasm64 give the same bits; scripts/audio_stream_same.py compares them, and tests/audio_streaming.mojo
compares a streamed render with a whole-file decode (the reference) and the FLAC decode with the source samples.

dr_mp3 reads the LAME header's encoder delay and padding, so calm.mp3 decodes to the source's 192000 frames and loops
without a gap (the step from its last frame to its first is 0.013 against the FLAC's 0.009; docs/audio-streaming.md)."""
from std.memory import ArcPointer

from miniaudio import MaLib
from miniaudio.decoder import Decoder

comptime STREAM_CHANNELS = 2


struct AudioStream(Movable):
    var name: String
    var lib: ArcPointer[MaLib]
    var rate: Int
    var dec: Decoder
    var length: Int  # frames at the output rate
    var compressed_bytes: Int
    var playing: Bool
    var loop: Bool
    var loop_start: Int  # output-rate frame the loop goes back to
    var gain: Float32
    var bus: Int
    var frames_out: Int  # frames rendered since `play`
    var loops: Int  # how many times the end was reached and the stream went back to `loop_start`
    var block: List[Float32]

    def __init__(out self, lib: ArcPointer[MaLib], name: String, var data: List[UInt8], rate: Int) raises:
        """`data` is a whole MP3 or FLAC file. Raises when miniaudio cannot open it."""
        if rate <= 0:
            raise Error("audio stream `" + name + "`: rate must be > 0")
        self.name = name
        self.lib = lib
        self.rate = rate
        self.compressed_bytes = len(data)
        self.dec = Decoder.from_memory(lib, data^, channels=UInt32(STREAM_CHANNELS), sample_rate=UInt32(rate))
        self.length = Int(self.dec.length_in_frames())
        self.playing = False
        self.loop = False
        self.loop_start = 0
        self.gain = 1.0
        self.bus = 0
        self.frames_out = 0
        self.loops = 0
        self.block = List[Float32]()

    def __init__(out self, *, deinit move: Self):
        self.name = move.name^
        self.lib = move.lib^
        self.rate = move.rate
        self.dec = move.dec^
        self.length = move.length
        self.compressed_bytes = move.compressed_bytes
        self.playing = move.playing
        self.loop = move.loop
        self.loop_start = move.loop_start
        self.gain = move.gain
        self.bus = move.bus
        self.frames_out = move.frames_out
        self.loops = move.loops
        self.block = move.block^

    def length_frames(self) -> Int:
        """Length at the output rate (miniaudio scales the file's length by the rate ratio)."""
        return self.length

    def _restart(mut self) raises:
        """A fresh decoder over the same bytes. A seek to 0 is not enough: miniaudio's resampler keeps part of its
        filter history across a seek (measured: calm.mp3 at 48 kHz, frame 0 differs by 3e-45 after an earlier read),
        so `play` would depend on what played before. The copy lives only until the old decoder is dropped."""
        var data = self.dec._memory.copy()
        self.dec = Decoder.from_memory(self.lib, data^, channels=UInt32(STREAM_CHANNELS), sample_rate=UInt32(self.rate))

    def play(mut self, bus: Int, gain: Float32 = 1.0, loop: Bool = False, loop_start: Int = 0) raises:
        """Start from the first frame."""
        if loop_start < 0:
            raise Error("audio stream `" + self.name + "`: loop_start must be >= 0")
        self._restart()
        self.playing = True
        self.loop = loop
        self.loop_start = loop_start
        self.gain = gain
        self.bus = bus
        self.frames_out = 0
        self.loops = 0

    def stop(mut self):
        self.playing = False

    def render(mut self, mut out: List[Float32], frames: Int) raises:
        """Add `frames` stereo frames of the stream, times `gain`, to `out` (interleaved, already sized, not cleared)."""
        var done = 0
        var stalls = 0
        while done < frames and self.playing:
            var got = Int(self.dec.read(self.block, UInt64(frames - done)))
            for i in range(2 * got):
                out[2 * done + i] += self.block[i] * self.gain
            done += got
            self.frames_out += got
            if not self.loop and Int(self.dec.cursor()) >= self.length:
                self.playing = False  # at the end exactly: stop now, not on the next block
                break
            if done < frames:
                if not self.loop:
                    self.playing = False
                    break
                if got == 0:
                    stalls += 1
                    if stalls > 1:  # a loop start at or past the end reads nothing: stop instead of spinning
                        self.playing = False
                        break
                else:
                    stalls = 0
                self.dec.seek(UInt64(self.loop_start))
                self.loops += 1

    def decode_all(mut self) raises -> List[Float32]:
        """The whole file in one read, from the first frame (the reference a streamed render is compared with). Leaves
        the stream stopped."""
        self.playing = False
        self._restart()
        var out = List[Float32]()
        _ = self.dec.read(out, UInt64(self.length + 4096))
        return out^
