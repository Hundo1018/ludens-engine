"""What a game asks of the host's videos (ludens-engine #142): play one over the whole screen, or on a screen in the world.

The host keeps one `VideoOut` and calls `GameMode.video(out)` after each step, as it does with `sound`; app/video_player.mojo plays.
A video is a packed `<name>.webm` and its sound, `<name>.mp3` or `<name>.flac` (scripts/assets/convert_video.py makes both). It is
read in pieces while it plays, so its length costs no memory.

    def video(mut self, mut out: VideoOut) raises:
        if self.opening:                       # a cutscene
            if out.state("intro") == .none:
                out.play("intro")
            out.fill_screen("intro")
            if self.skip_pressed or out.over("intro"):
                out.stop("intro")
                self.opening = False
        else:                                  # a television in the room
            if out.state("news") == .none:
                out.play("news", loop=True, gain=0.5)
            out.show("news", self.tv_center, self.tv_right, self.tv_up)

`fill_screen` and `show` are asked for again in every call: what is not asked for is not drawn, and plays on. The picture follows
the sound: when the sound waits for its file, the picture waits too, and when a picture is late it is left out.

Videos do not touch the simulation, and the simulation must not depend on them: when a picture arrives is up to the network and the
machine. A game whose story goes on when a video is over keeps that outside what it saves and hashes, or counts ticks instead.

A restart (`GameMode.reset`) or an opened bug report ends every video and begins with an empty `VideoOut` (`fresh` is True)."""
from std.math import isfinite
from app.audio_event import BUS_COUNT, BUS_MASTER, BUS_VOICE
from geometry.vec import Vec3




enum VideoState(Equatable, ImplicitlyCopyable, Writable):
    case none  # not asked for, or stopped
    case loading  # no picture yet: the file is on its way, or the pack does not have it
    case playing
    case paused
    case ended  # the last picture stays until `stop`
    case failed  # `VideoOut.error` says why


struct VideoAsk(Copyable, Movable):
    var name: String
    var loop: Bool
    var bus: Int
    var gain: Float32
    var start: Bool  # from the first picture on; the host clears it
    var stop: Bool
    var paused: Bool
    # written by the host
    var state: VideoState
    var time_ms: Int
    var error: String

    def __init__(out self, name: String):
        self.name = name
        self.loop = False
        self.bus = BUS_VOICE
        self.gain = 1.0
        self.start = False
        self.stop = False
        self.paused = False
        self.state = .none
        self.time_ms = 0
        self.error = String()


@fieldwise_init
struct VideoScreen(Copyable, Movable):
    """Where a video is drawn: the whole picture, or a rectangle in the world."""

    var name: String
    var full: Bool
    var center: Vec3
    var right: Vec3  # from the centre to the middle of its right edge
    var up: Vec3  # from the centre to the middle of its upper edge


struct VideoOut(Movable):
    var videos: List[VideoAsk]
    var screens: List[VideoScreen]
    var fresh: Bool

    def __init__(out self):
        self.videos = List[VideoAsk]()
        self.screens = List[VideoScreen]()
        self.fresh = True

    def _find(self, name: String) -> Int:
        for i in range(len(self.videos)):
            if self.videos[i].name == name:
                return i
        return -1

    def play(mut self, name: String, loop: Bool = False, bus: Int = BUS_VOICE, gain: Float32 = 1.0) raises:
        """Play `name` from its start (again, if it is playing). Its sound goes to `bus`; on the voice bus it lowers the music."""
        if bus <= BUS_MASTER or bus >= BUS_COUNT:
            raise Error("video: no bus " + String(bus) + " for its sound")
        if not isfinite(gain) or gain < 0:
            raise Error("video: a gain is >= 0")
        var i = self._find(name)
        if i < 0:
            self.videos.append(VideoAsk(name))
            i = len(self.videos) - 1
        ref v = self.videos[i]
        v.loop = loop
        v.bus = bus
        v.gain = gain
        v.start = True
        v.stop = False
        v.paused = False
        v.state = .loading
        v.time_ms = 0
        v.error = String()

    def stop(mut self, name: String):
        """End it and free what it holds; a skipped cutscene is stopped."""
        var i = self._find(name)
        if i >= 0:
            self.videos[i].stop = True
            self.videos[i].start = False
            self.videos[i].state = .none

    def pause(mut self, name: String, on: Bool = True):
        var i = self._find(name)
        if i >= 0:
            self.videos[i].paused = on

    def set_gain(mut self, name: String, gain: Float32) raises:
        if not isfinite(gain) or gain < 0:
            raise Error("video: a gain is >= 0")
        var i = self._find(name)
        if i >= 0:
            self.videos[i].gain = gain

    def state(self, name: String) -> VideoState:
        var i = self._find(name)
        return self.videos[i].state if i >= 0 else VideoState.none

    def over(self, name: String) -> Bool:
        """It was played to its end, or cannot be played: a cutscene goes on either way."""
        var s = self.state(name)
        return s == .ended or s == .failed

    def time_ms(self, name: String) -> Int:
        """How far it is, from its start; a loop counts on."""
        var i = self._find(name)
        return self.videos[i].time_ms if i >= 0 else 0

    def error(self, name: String) -> String:
        var i = self._find(name)
        return self.videos[i].error if i >= 0 else String()

    def fill_screen(mut self, name: String):
        """Draw it over the scene and under the HUD, as large as fits, with black bars where its shape differs from the screen's."""
        self.screens.append(VideoScreen(name, True, Vec3(0), Vec3(0), Vec3(0)))

    def show(mut self, name: String, center: Vec3, right: Vec3, up: Vec3):
        """Draw it on a rectangle in the world, as large as fits, black beside it. `right` and `up` reach from the centre to the
        edges. It gives its own light, things in front hide it, and it is seen from the front only."""
        self.screens.append(VideoScreen(name, False, center, right, up))

    def drop_past(mut self):
        """Forget the videos that were to play once: they belong to frames that are over (a bug report was replayed)."""
        var kept = List[VideoAsk]()
        for v in self.videos:
            if v.loop:
                kept.append(v.copy())
        self.videos = kept^
