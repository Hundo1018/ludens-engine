// One packed track through the real module (#142), the same way under node, in a page (scripts/music_stream.mjs sends this function
// to Chrome as text) and in the Linux shell (shell/native/w2c_host.c, music_main): frames of 1600 sound frames each, every sample
// that was heard hashed, from the first block that is not silent.
/**
 * @param m   { call(name, ...args), text(string) -> [pointer, length], alloc(bytes), words(pointer, n) -> Uint32Array, json(length) }
 * @param how { name, loop: the 48 kHz frame a loop goes back to or -1, frames: of sound to hear, pause: () => a promise, every frame }
 */
export async function drive(m, app, { name, loop, frames, pause }) {
  const N = 1600, buf = m.alloc(N * 8), [np, nl] = m.text(name);
  for (let bus = 1; bus <= 5; bus++) m.call("app_set_bus", app, bus, 0, bus === 3 ? 0 : 1); // only the track is heard
  if (m.call("app_stream", app, np, nl, 3, 1, loop >= 0 ? 1 : 0, Math.max(loop, 0)) !== 0) throw new Error("no stream " + name);
  let hash = 2166136261, heard = 0, silent = 0, startMs = -1, worstMs = 0;
  const t0 = performance.now();
  while (heard < frames && silent < 20000) {
    m.call("app_frame", app, 1 / 60);
    const a = performance.now();
    if (m.call("app_audio_render", app, buf, N) !== 0) throw new Error("app_audio_render failed");
    worstMs = Math.max(worstMs, performance.now() - a);
    const w = m.words(buf, 2 * N);
    if (heard || w.some((v) => (v << 1) !== 0)) {
      if (!heard) startMs = a - t0;
      for (let i = 0; i < 2 * N; i++) { hash = Math.imul(hash ^ w[i], 16777619); hash ^= hash >>> 15; }
      heard += N;
    } else silent++;
    await pause(heard);
  }
  const streams = m.json(m.call("app_stream_report", app));
  return { hash: hash >>> 0, heard, silent: silent * N, startMs, worstMs, streams };
}
