/**
 * TV diagnostics: a ring of recent events (image failures, player events,
 * errors), shown under Settings → Diagnostics and, when the build sets
 * VITE_TV_LOG, sent to that address (a log listener on a computer on the same
 * network, scripts/tvlog.mjs). Access tokens are stripped from every address.
 */

export type DiagEntry = { at: string; kind: string; detail: string };

const MAX = 400;
const entries: DiagEntry[] = [];
let pending: DiagEntry[] = [];
const target = (import.meta.env.VITE_TV_LOG as string | undefined) || "";
let timer = 0;

/** Removes tokens and device ids from addresses so a log can be shared. */
export function scrubUrl(text: string) {
  return text.replace(/(ApiKey|api_key|Token|DeviceId|PlaySessionId|tag)=[^&\s"]+/gi, "$1=…");
}

function clock() {
  const now = new Date();
  return `${now.toTimeString().slice(0, 8)}.${String(now.getMilliseconds()).padStart(3, "0")}`;
}

export function diag(kind: string, detail: unknown = "") {
  const text = typeof detail === "string" ? detail : safeJson(detail);
  const entry = { at: clock(), kind, detail: scrubUrl(text).slice(0, 1500) };
  entries.push(entry);
  if (entries.length > MAX) entries.shift();
  if (!target) return;
  pending.push(entry);
  if (!timer) timer = window.setTimeout(flush, 1500);
}

function safeJson(value: unknown) {
  try {
    return JSON.stringify(value);
  } catch {
    return String(value);
  }
}

function flush() {
  timer = 0;
  if (!pending.length) return;
  const batch = pending;
  pending = [];
  fetch(target, { method: "POST", body: JSON.stringify(batch), headers: { "Content-Type": "text/plain" } }).catch(() => {
    // The listener isn't running; keep the last few for when it is.
    pending = [...batch.slice(-50), ...pending];
  });
}

export function diagEntries() {
  return entries.slice();
}

export function installDiag() {
  window.addEventListener("error", (event) => diag("js-error", `${event.message} @ ${event.filename}:${event.lineno}`));
  window.addEventListener("unhandledrejection", (event) => {
    const reason = event.reason as { message?: string } | undefined;
    diag("rejection", reason?.message ?? String(event.reason));
  });
  // Images that fail load as error events on the element; they don't bubble, so listen in capture.
  let loaded = 0;
  let probed = 0;
  document.addEventListener(
    "error",
    (event) => {
      const element = event.target as HTMLElement;
      if (!(element instanceof HTMLImageElement)) return;
      const src = element.currentSrc || element.src;
      diag("img-error", src);
      // For the first few, ask the server directly what it answers.
      if (++probed <= 3) {
        fetch(src)
          .then((response) => diag("img-probe", `HTTP ${response.status} ${response.headers.get("content-type") ?? ""} ${response.headers.get("content-length") ?? ""}`))
          .catch((err: Error) => diag("img-probe", `failed: ${err.message}`));
      }
    },
    true,
  );
  document.addEventListener(
    "load",
    (event) => {
      const element = event.target as HTMLElement;
      if (!(element instanceof HTMLImageElement)) return;
      loaded++;
      // The first few in full (size and layout), then a count now and then.
      if (loaded <= 3) {
        const rect = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        diag("img-load", { src: element.currentSrc, natural: `${element.naturalWidth}x${element.naturalHeight}`, box: `${Math.round(rect.width)}x${Math.round(rect.height)}@${Math.round(rect.left)},${Math.round(rect.top)}`, opacity: style.opacity, visibility: style.visibility, display: style.display });
      } else if (loaded % 25 === 0) diag("img-load-count", String(loaded));
    },
    true,
  );
  // Every key that isn't an arrow or OK, to see what the remote sends.
  window.addEventListener(
    "keydown",
    (event) => {
      if (/^Arrow|^Enter$/.test(event.key)) return;
      diag("key", `${event.key} (${event.keyCode})`);
    },
    true,
  );
  // The red button: "this is where it went wrong", with what the player was doing.
  window.addEventListener(
    "keydown",
    (event) => {
      if (event.key !== "ColorF0Red") return;
      const player = (window as unknown as { webapis?: { avplay?: { getState(): string; getCurrentTime(): number; getCurrentStreamInfo(): { type: string; index: number; extra_info: string }[] } } }).webapis?.avplay;
      let state = "";
      try {
        state = player ? `${player.getState()} at ${(player.getCurrentTime() / 1000).toFixed(1)}s, playing ${player.getCurrentStreamInfo().map((track) => `${track.type}#${track.index} ${track.extra_info}`).join(" | ")}` : "no native player";
      } catch (err) {
        state = `state unavailable: ${(err as Error).message}`;
      }
      const video = document.querySelector<HTMLVideoElement>(".web-player video");
      diag("MARK", `${state}${video?.src ? ` · video t=${video.currentTime.toFixed(1)} paused=${video.paused}` : ""}`);
    },
    true,
  );
  // A card image after Home has drawn, to see whether it's on screen.
  window.setTimeout(() => {
    const image = document.querySelector<HTMLImageElement>(".card img");
    if (!image) return diag("card-img", "none on screen");
    const rect = image.getBoundingClientRect();
    const style = getComputedStyle(image);
    diag("card-img", { complete: image.complete, natural: `${image.naturalWidth}x${image.naturalHeight}`, box: `${Math.round(rect.width)}x${Math.round(rect.height)}@${Math.round(rect.left)},${Math.round(rect.top)}`, opacity: style.opacity, visibility: style.visibility, z: style.zIndex, position: style.position });
  }, 6000);
  diag("start", { ua: navigator.userAgent, screen: `${screen.width}x${screen.height}`, viewport: `${innerWidth}x${innerHeight}`, dpr: devicePixelRatio, webapis: Boolean((window as unknown as { webapis?: unknown }).webapis) });
}
