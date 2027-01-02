"""The host's video decoders (ludens-engine #142): a browser's WebCodecs, libvpx beside the Linux executable, Android's MediaCodec.
Compressed pictures go in, in the order of the file; decoded ones come out as I420, in the order they are shown, some frames later.
The host works on threads of its own and keeps at most a few pictures in and out, so a caller that does not take them is refused
new ones rather than filling the memory."""
from std.ffi import external_call
from app.video_player import VideoDecoding
from game.webm import VideoCodec


struct OsVideoDecoder(VideoDecoding):
    """Decoder `id` of the host: a small number the caller picks, free since its `close`."""

    var id: Int32

    def __init__(out self, id: Int):
        self.id = Int32(id)

    def open(mut self, codec: VideoCodec, width: Int, height: Int) -> Bool:
        return external_call["os_video_open", Int32](self.id, Int32(codec.code()), Int32(width), Int32(height)) == 0

    def decode(mut self, data: Span[UInt8, _], time_us: Int, key: Bool) -> Int:
        return Int(external_call["os_video_decode", Int32](
            self.id, UInt64(Int(data.unsafe_ptr())), UInt64(len(data)), Int64(time_us), Int32(1 if key else 0)
        ))

    def flush(mut self):
        _ = external_call["os_video_flush", Int32](self.id)

    def ready(mut self, n: Int) -> Int:
        return Int(external_call["os_video_ready", Int64](self.id, Int32(n)))

    def take(mut self, mut into: List[UInt8]) -> Int:
        return Int(external_call["os_video_take", Int64](self.id, UInt64(Int(into.unsafe_ptr())), UInt64(len(into))))

    def drop(mut self):
        _ = external_call["os_video_take", Int64](self.id, UInt64(0), UInt64(0))

    def close(mut self):
        _ = external_call["os_video_close", Int32](self.id)
