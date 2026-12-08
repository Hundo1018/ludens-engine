# Compressed music fixtures (#142)

`calm.flac` (48 kHz, stereo, 16-bit, lossless) and `calm.mp3` (44.1 kHz, stereo, 128 kbit/s CBR). Both hold the
committed music loops `assets/audio/calm_pad.lsound` (left) and `calm_perc.lsound` (right): 192000 frames.

They are encoded by `scripts/assets/gen_stream_fixtures.py`, which needs ffmpeg. The script's `--check` needs no ffmpeg:
it compares the source hash and the file hashes with `stream.json`. Nothing from outside the repository goes in, so the
files carry the music's licence (`assets/audio/LICENSE.txt`, MIT). The tests are tests/audio_streaming.mojo,
`scripts/audio_stream_same.py` and `scripts/audio_app_check.py`.
