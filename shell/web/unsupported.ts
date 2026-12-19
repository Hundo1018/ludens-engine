// What a visitor is told when the page cannot run: which of the two things it needs (WebGPU, wasm memory64) the browser lacks,
// why, which devices do work, and the next step (open the same link on a computer). Pure: a navigator-like object in, text out,
// so tests/test_unsupported.mjs checks it without a browser. app.ts draws it.
export interface Env { userAgent: string; platform: string; maxTouchPoints: number; hasGpu: boolean; hasMemory64: boolean }
export interface Explained { english: string; lines: string[]; ios: boolean; samsung: boolean }

// Every browser on an iPhone or iPad is WebKit (Apple's rule), and iPadOS reports itself as a Mac with a touch screen.
export function isIos(e: Pick<Env, "userAgent" | "platform" | "maxTouchPoints">): boolean {
  return /iPhone|iPad|iPod/.test(e.userAgent) || (e.platform === "MacIntel" && e.maxTouchPoints > 1);
}

// Samsung model numbers (SM-S..., SM-G...): the Exynos models with the Xclipse GPU are among them; the user agent does not name the chip.
export function isSamsung(e: Pick<Env, "userAgent">): boolean {
  return /Android/.test(e.userAgent) && /\bSM-[A-Z]\d/.test(e.userAgent);
}

export function explain(e: Env): Explained {
  if (e.hasGpu && e.hasMemory64) return { english: "", lines: [], ios: false, samsung: false };
  const ios = isIos(e);
  const samsung = isSamsung(e);
  const english = !e.hasGpu ? "This page needs WebGPU, which this browser does not offer."
    : "This page needs 64-bit WebAssembly memory (memory64), which this browser does not offer.";
  const lines: string[] = ["這台裝置不能開 Ludens"];
  if (ios) {
    lines.push("原因：iPhone 與 iPad 的 Safari（所有瀏覽器都用它）沒有 wasm memory64。");
    lines.push("引擎是 wasm64，需要 WebGPU 與 memory64 兩者。");
  } else if (!e.hasMemory64) {
    lines.push("原因：這個瀏覽器沒有 wasm memory64。");
  } else if (samsung) {
    lines.push("原因：這個瀏覽器沒有 WebGPU。Samsung Exynos 機型（Xclipse GPU）的 Chrome 目前沒有。");
  } else {
    lines.push("原因：這個瀏覽器沒有 WebGPU（或它被關掉了）。");
  }
  lines.push("可以用的裝置：");
  lines.push("· Android 12 以上、Chrome 121 以上（要有 WebGPU 的機型）");
  lines.push("· 電腦的 Chrome 133、Firefox 134 以上");
  lines.push("在電腦打開同一個連結；草稿用 更多 > 草稿與說明… 存成檔再搬過去。");
  return { english, lines, ios, samsung };
}
