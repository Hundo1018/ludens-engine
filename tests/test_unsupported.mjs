// shell/web/unsupported.ts: the page that says why this device cannot run Ludens.  node tests/test_unsupported.mjs
const { explain, isIos, isSamsung } = await import(new URL("../shell/web/unsupported.ts", import.meta.url));

let failed = 0;
function check(cond, label) {
  console.log(`${cond ? "[PASS]" : "[FAIL]"} unsupported - ${label}`);
  if (!cond) failed++;
}

const IPHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1";
const IPAD_AS_MAC = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15";
const S24 = "Mozilla/5.0 (Linux; Android 14; SM-S921B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";
const PIXEL = "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Mobile Safari/537.36";
const DESKTOP = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36";
const env = (userAgent, platform, maxTouchPoints, hasGpu, hasMemory64) => ({ userAgent, platform, maxTouchPoints, hasGpu, hasMemory64 });

check(explain(env(DESKTOP, "Linux x86_64", 0, true, true)).lines.length === 0, "a browser with both: nothing to say");
const a = explain(env(IPHONE, "iPhone", 5, false, false));
check(a.ios && a.english.includes("WebGPU") && a.lines.some((l) => l.includes("memory64")) && a.lines.some((l) => l.includes("電腦")), "iPhone: WebGPU named first in English, memory64 as the reason, a computer as the way out");
const b = explain(env(IPAD_AS_MAC, "MacIntel", 5, true, false));
check(b.ios && b.english.includes("memory64") && b.lines[1].includes("iPhone 與 iPad"), "an iPad that calls itself a Mac (touch points > 1): recognised, the memory64 reason");
check(!isIos(env(IPAD_AS_MAC, "MacIntel", 0, true, true)), "a real Mac (no touch points) is not an iPad");
const c = explain(env(S24, "Linux armv8l", 5, false, true));
check(c.samsung && !c.ios && c.lines[1].includes("Exynos") && c.lines[1].includes("WebGPU"), "Samsung SM-S921B with no WebGPU: the Exynos note");
check(!isSamsung(env(PIXEL)) && !explain(env(PIXEL, "Linux armv8l", 5, false, true)).lines[1].includes("Exynos"), "a Pixel with no WebGPU: no Exynos note");
check(explain(env(DESKTOP, "Linux x86_64", 0, false, true)).lines[1].includes("WebGPU"), "a desktop with WebGPU off: says WebGPU");
check(explain(env(DESKTOP, "Linux x86_64", 0, true, false)).lines[1].includes("memory64"), "a desktop without memory64: says memory64");
check(explain(env("", "", 0, false, false)).lines.length > 3, "an empty user agent still gets the whole text");
check(explain(env(IPHONE, "iPhone", 5, false, false)).lines.every((l) => !l.includes("undefined") && l.trim().length > 0), "no empty or broken line");
if (failed) { console.log(`unsupported: ${failed} failed`); process.exit(1); }
console.log("unsupported: all passed");
