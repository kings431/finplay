/**
 * Plays through an HTML video element, for the TV app and plain browser tabs.
 * Mirrors the desktop player's surface (events, mpv-style requests) so the
 * playback provider drives both the same way.
 */
import type { PlayerEvent } from "./types";
import type { PlayRequest } from "./player";
import { avplay, avplayObject, tvEngine, trackLanguage, type AVPlay } from "./avplay";
import { diag } from "./tv/diag";

type Segment = { type: string; start: number; end: number };
type Cue = { from: number; to: number; text: string };
type HlsInstance = { destroy(): void; audioTracks: unknown[]; audioTrack: number };

const playerHandlers = new Set<(event: PlayerEvent) => void>();
const nextHandlers = new Set<() => void>();

let video: HTMLVideoElement | null = null;
let captions: HTMLDivElement | null = null;
let hls: HlsInstance | null = null;
let request: PlayRequest | null = null;
let segments: Segment[] = [];
let ended = false;
let skipped = new Set<string>();
/** Where a stream is starting, reported until the video gets there so the clock doesn't flash 0:00. */
let pendingStart: number | null = null;
let cues: Cue[] = [];
let shownCue = "";
let subtitleLoad: AbortController | null = null;
/** Which player has the current stream: the browser's <video>, or the TV's native AVPlay. */
let engine: "video" | "avplay" = "video";
/** AVPlay's clock, kept from its callbacks so reading it never calls into the player. */
let av = { time: 0, duration: 0, paused: false, started: false };
/** Bumped by every play and stop, so a slow open that finishes late is ignored. */
let generation = 0;
/** Time updates reach React at most this often; each one re-renders the controls. */
const TICK_MS = 500;
let lastTick = 0;

function currentTime() {
  return engine === "avplay" ? av.time : (video?.currentTime ?? 0);
}

function currentDuration() {
  if (engine === "avplay") return av.duration;
  return video && Number.isFinite(video.duration) ? video.duration : 0;
}

function isPaused() {
  return engine === "avplay" ? av.paused : (video?.paused ?? true);
}

/** A time update: skips and captions follow every one, React only every TICK_MS. */
function tick() {
  if (pendingStart !== null && Math.abs(currentTime() - pendingStart) < 3) pendingStart = null;
  autoSkip();
  showCue();
  const at = performance.now();
  if (at - lastTick < TICK_MS) return;
  lastTick = at;
  emit("status");
}

function emit(kind: PlayerEvent["kind"], reason = "", detail = "") {
  const element = video;
  if (!element) return;
  const event: PlayerEvent = {
    kind,
    time: pendingStart ?? (currentTime() || 0),
    duration: currentDuration(),
    paused: isPaused(),
    ended,
    reason,
    detail,
    embedded: true,
    volume: engine === "avplay" ? 100 : Math.round(element.volume * 100),
    muted: engine === "avplay" ? false : element.muted,
    rate: element.playbackRate,
  };
  for (const handler of playerHandlers) handler(event);
}

function element() {
  if (video) return video;
  const host = document.createElement("div");
  host.className = "web-player";
  const created = document.createElement("video");
  created.autoplay = true;
  created.playsInline = true;
  created.preload = "auto";
  host.appendChild(created);
  const overlay = document.createElement("div");
  overlay.className = "web-subs";
  overlay.setAttribute("aria-live", "off");
  host.appendChild(overlay);
  document.body.appendChild(host);
  for (const name of ["play", "pause", "ratechange", "volumechange", "loadedmetadata"]) {
    created.addEventListener(name, () => {
      if (engine === "video") emit("status");
    });
  }
  created.addEventListener("seeked", () => {
    if (engine !== "video") return;
    showCue();
    emit("status");
  });
  created.addEventListener("timeupdate", () => {
    if (engine === "video") tick();
  });
  created.addEventListener("ended", () => {
    if (engine === "video") finished();
  });
  for (const name of ["waiting", "stalled", "playing", "emptied", "loadedmetadata"]) {
    created.addEventListener(name, () => {
      if (engine === "video" && request) diag(`video-${name}`, `t=${created.currentTime.toFixed(1)} buffered=${created.buffered.length ? created.buffered.end(created.buffered.length - 1).toFixed(1) : 0}`);
    });
  }
  created.addEventListener("error", () => {
    if (!request || engine !== "video") return;
    const code = created.error?.code;
    diag("video-error", `code=${code} ${created.error?.message ?? ""}`);
    const detail = code === 4 ? "this TV can't decode the format" : code === 2 ? "network error" : created.error?.message ?? "";
    emit("status", "error", request.live && created.currentTime > 5 ? LIVE_DROPPED : detail);
  });
  video = created;
  captions = overlay;
  return created;
}

/** The error detail for a live channel that stopped arriving after it played. */
export const LIVE_DROPPED = "live stream dropped";

function finished() {
  if (!request || ended) return;
  // Live TV never ends on its own: the source went away, so ask for it again.
  if (request.live) {
    emit("status", "error", LIVE_DROPPED);
    return;
  }
  ended = true;
  emit("status");
  if (request.nextTitle) for (const handler of nextHandlers) handler();
  else {
    emit("closed");
    // Nothing follows: give the decoder back and uncover the app.
    webStop();
  }
}

function parseSegments(value: string): Segment[] {
  return value
    .split(";")
    .map((part) => part.split(":"))
    .filter((part) => part.length === 3)
    .map(([type, start, end]) => ({ type, start: Number(start), end: Number(end) }));
}

/** Intro or credits segment under `time` that can be skipped, if any. */
export function webSegment(time: number) {
  return segments.find((segment) => /^(Intro|Outro|Recap|Preview)$/.test(segment.type) && time >= segment.start && time < segment.end - 1) ?? null;
}

export function webHasNext() {
  return Boolean(request?.nextTitle);
}

export function webNextTitle() {
  return request?.nextTitle ?? "";
}

export function webPlayNext() {
  for (const handler of nextHandlers) handler();
}

export function webSetNext(title: string) {
  if (request) request = { ...request, nextTitle: title };
}

function autoSkip() {
  if (!request?.autoSkip || !video) return;
  const segment = webSegment(currentTime());
  if (!segment || segment.type === "Outro" || skipped.has(`${segment.start}`)) return;
  skipped.add(`${segment.start}`);
  seekTo(segment.end);
}

function seconds(stamp: string) {
  const parts = stamp.split(":").map(Number);
  return parts.reduce((total, part) => total * 60 + part, 0);
}

function parseVtt(text: string): Cue[] {
  const list: Cue[] = [];
  for (const block of text.replace(/\r/g, "").split(/\n{2,}/)) {
    const lines = block.split("\n");
    const at = lines.findIndex((line) => line.includes("-->"));
    if (at < 0) continue;
    const [start, end] = lines[at].split("-->");
    const from = seconds(start.trim());
    const to = seconds(end.trim().split(/\s+/)[0]);
    const body = lines
      .slice(at + 1)
      .join("\n")
      .replace(/<[^>]*>/g, "")
      .replace(/&lt;/g, "<")
      .replace(/&gt;/g, ">")
      .replace(/&nbsp;/g, " ")
      .replace(/&amp;/g, "&")
      .trim();
    if (body && to > from) list.push({ from, to, text: body });
  }
  return list.sort((a, b) => a.from - b.from);
}

/** Drawn by the app rather than as a text track: TVs style `::cue` unreliably,
 * and this follows the subtitle size and colour settings everywhere. */
function showCue() {
  if (!captions || !video) return;
  const now = currentTime();
  let text = "";
  for (const cue of cues) {
    if (cue.from > now) break;
    if (cue.to > now) text = text ? `${text}\n${cue.text}` : cue.text;
  }
  if (text === shownCue) return;
  shownCue = text;
  captions.textContent = "";
  if (!text) return;
  const line = document.createElement("span");
  line.textContent = text;
  captions.appendChild(line);
}

/** Shows this WebVTT file, or no subtitles. */
export async function webSubtitle(file: { url: string } | null) {
  subtitleLoad?.abort();
  subtitleLoad = null;
  cues = [];
  showCue();
  if (!file) return;
  const load = new AbortController();
  subtitleLoad = load;
  const response = await fetch(file.url, { signal: load.signal });
  if (!response.ok) throw new Error(`Subtitles could not load (${response.status}).`);
  const parsed = parseVtt(await response.text());
  if (subtitleLoad !== load) return;
  cues = parsed;
  showCue();
}

/** Switches audio inside the current stream when it carries every track, as
 * direct-played files can. `ordinal` counts the file's audio tracks from zero. */
export function webAudioTrack(ordinal: number, count: number) {
  if (engine === "avplay") {
    const player = avplay();
    try {
      const tracks = (player?.getTotalTrackInfo() ?? []).filter((track) => track.type === "AUDIO");
      if (!player || tracks.length !== count || count < 2) return false;
      player.setSelectTrack("AUDIO", tracks[ordinal].index);
      return true;
    } catch {
      return false;
    }
  }
  if (hls && hls.audioTracks.length === count && count > 1) {
    hls.audioTrack = ordinal;
    return true;
  }
  const audio = (video as (HTMLVideoElement & { audioTracks?: ArrayLike<{ enabled: boolean }> }) | null)?.audioTracks;
  if (hls || !audio || audio.length !== count || count < 2) return false;
  for (let index = 0; index < audio.length; index++) audio[index].enabled = index === ordinal;
  return true;
}

function seekTo(seconds: number) {
  if (engine === "avplay") {
    const player = avplay();
    av.time = Math.max(0, seconds);
    try {
      player?.seekTo(Math.round(av.time * 1000), () => emit("status"), () => {});
    } catch {
      // Seeking a live stream or before it is ready is refused; nothing moves.
    }
    return;
  }
  if (video) video.currentTime = seconds;
}

/** Sets up what both players share, then hands the stream to AVPlay on a TV
 * (falling back to <video> if it refuses), or to <video> elsewhere. */
export async function webPlay(next: PlayRequest) {
  if (next.downloadId) throw new Error("Downloads play in the Finplay desktop app.");
  const target = element();
  webStop();
  const mine = ++generation;
  request = next;
  ended = false;
  skipped = new Set();
  lastTick = 0;
  segments = parseSegments(next.segments);
  target.playbackRate = next.playbackSpeed || 1;
  document.documentElement.style.setProperty("--sub-scale", String(next.subtitleScale || 1));
  document.documentElement.style.setProperty("--sub-color", next.subtitleColor || "#ffffff");
  if (next.subtitleFont) document.documentElement.style.setProperty("--sub-font", next.subtitleFont);
  else document.documentElement.style.removeProperty("--sub-font");
  const chosen = (next.subtitles ?? []).find((subtitle) => subtitle.selected);
  void webSubtitle(chosen ?? null).catch(() => {});
  const start = next.startSeconds;
  pendingStart = start > 0 ? start : null;
  document.documentElement.toggleAttribute("data-web-video", true);
  const player = avplay();
  diag("play", { url: next.url, engine: player && tvEngine() === "native" ? "avplay" : "video", live: next.live, height: next.height, badge: next.badge, start: next.startSeconds });
  if (player && tvEngine() === "native") {
    try {
      await playNative(player, next, mine);
      return;
    } catch (err) {
      if (mine !== generation) return;
      closeNative(player);
      reportFallback(err);
    }
  }
  await playVideo(target, next, start);
}

/** Why AVPlay gave up, kept for the next crash report and the console. */
function reportFallback(err: unknown) {
  const reason = err instanceof Error ? err.message : String(err);
  console.warn(`Native player failed (${reason}); using the browser player.`);
  diag("avplay-fallback", reason);
}

async function playVideo(target: HTMLVideoElement, next: PlayRequest, start: number) {
  engine = "video";
  document.documentElement.removeAttribute("data-avplay");
  target.addEventListener(
    "loadedmetadata",
    () => {
      if (start > 0 && Math.abs(target.currentTime - start) > 1) target.currentTime = start;
    },
    { once: true },
  );
  const hlsUrl = /\.m3u8(\?|$)/i.test(next.url);
  // The TV's own HLS player uses its hardware decoders; desktop browsers that
  // claim HLS support are patchier than hls.js.
  const Hls = hlsUrl && !("tizen" in window) ? (await import("hls.js")).default : null;
  if (Hls?.isSupported()) {
    const instance = new Hls({ startPosition: start > 0 ? start : -1 });
    instance.on(Hls.Events.ERROR, (_event, data) => {
      const code = data.response?.code;
      if (data.fatal) emit("status", "error", code ? `${data.details} (HTTP ${code})` : data.details);
    });
    instance.loadSource(next.url);
    instance.attachMedia(target);
    hls = instance;
  } else {
    target.src = next.url;
  }
  await target.play().catch(() => {
    // Autoplay can be refused before the first remote press; the play button still works.
  });
}

/** Live tuners can take a while to hand over a stream. */
const PREPARE_TIMEOUT_MS = 45_000;

function playNative(player: AVPlay, next: PlayRequest, mine: number) {
  engine = "avplay";
  av = { time: next.startSeconds > 0 ? next.startSeconds : 0, duration: 0, paused: false, started: false };
  avplayObject();
  document.documentElement.toggleAttribute("data-avplay", true);
  player.open(next.url);
  player.setDisplayRect(0, 0, 1920, 1080);
  player.setDisplayMethod("PLAYER_DISPLAY_MODE_LETTER_BOX");
  if ((next.height ?? 0) > 1200) {
    try {
      player.setStreamingProperty("SET_MODE_4K", "TRUE");
    } catch {
      // Not a 4K panel; it plays scaled down.
    }
  }
  return new Promise<void>((resolve, reject) => {
    let settled = false;
    const fail = (reason: string) => {
      if (settled) return;
      settled = true;
      window.clearTimeout(timeout);
      reject(new Error(reason));
    };
    const timeout = window.setTimeout(() => fail("timed out opening the stream"), PREPARE_TIMEOUT_MS);
    player.setListener({
      oncurrentplaytime: (ms) => {
        if (mine !== generation) return;
        // A heartbeat every 10 seconds, and any jump backwards (a stream restarting).
        if (ms < av.time * 1000 - 2000 || Math.floor(ms / 10_000) !== Math.floor(av.time / 10)) diag("avplay-time", `${(ms / 1000).toFixed(1)}s`);
        av.time = ms / 1000;
        if (!av.started && ms > 0) av.started = true;
        tick();
      },
      onbufferingstart: () => {
        if (mine === generation) diag("avplay-buffering", `start at ${av.time.toFixed(1)}s`);
      },
      onbufferingcomplete: () => {
        if (mine !== generation) return;
        diag("avplay-buffering", `done at ${av.time.toFixed(1)}s`);
        emit("status");
      },
      onevent: (type, data) => {
        if (mine === generation) diag("avplay-event", `${type} ${data ?? ""}`);
      },
      onstreamcompleted: () => {
        if (mine !== generation) return;
        diag("avplay-completed", `at ${av.time.toFixed(1)}s`);
        finished();
      },
      onerror: (type) => {
        if (mine !== generation) return;
        diag("avplay-error", `${type} started=${av.started} at ${av.time.toFixed(1)}s`);
        // Before anything played, let the browser player try instead.
        if (!settled) return fail(type);
        if (!av.started && !ended) {
          closeNative(player);
          reportFallback(type);
          const target = element();
          void playVideo(target, next, next.startSeconds);
          return;
        }
        emit("status", "error", request?.live ? LIVE_DROPPED : nativeError(type));
      },
    });
    player.prepareAsync(
      () => {
        if (mine !== generation || settled) return;
        settled = true;
        window.clearTimeout(timeout);
        const length = player.getDuration();
        try {
          diag("avplay-ready", { duration: length, tracks: player.getTotalTrackInfo().map((track) => `${track.type}#${track.index} ${trackLanguage(track)} ${track.extra_info}`) });
        } catch {
          diag("avplay-ready", { duration: length });
        }
        // Live streams report nothing, or a day or more.
        av.duration = length > 0 && length < 86_400_000 ? length / 1000 : 0;
        const begin = () => {
          if (mine !== generation) return;
          player.play();
          av.paused = false;
          emit("status");
          resolve();
        };
        if (next.startSeconds > 0 && av.duration > 0) {
          try {
            player.seekTo(Math.round(next.startSeconds * 1000), begin, begin);
          } catch {
            begin();
          }
        } else begin();
      },
      (error) => fail(error instanceof Error ? error.message : String((error as { name?: string })?.name ?? error)),
    );
  });
}

function nativeError(type: string) {
  if (/CONNECTION|NETWORK|TIMEOUT/i.test(type)) return "network error";
  if (/NOT_SUPPORTED|UNSUPPORTED|INVALID/i.test(type)) return "this TV can't decode the format";
  return type.replace(/^PLAYER_ERROR_/, "").replace(/_/g, " ").toLowerCase();
}

function closeNative(player: AVPlay | null) {
  if (!player) return;
  try {
    const state = player.getState();
    if (state !== "NONE" && state !== "IDLE") player.stop();
  } catch {
    // Already stopped.
  }
  try {
    player.close();
  } catch {
    // Never opened.
  }
}

export function webStop() {
  generation++;
  if (engine === "avplay") closeNative(avplay());
  engine = "video";
  av = { time: 0, duration: 0, paused: false, started: false };
  document.documentElement.removeAttribute("data-avplay");
  hls?.destroy();
  hls = null;
  request = null;
  segments = [];
  pendingStart = null;
  subtitleLoad?.abort();
  subtitleLoad = null;
  cues = [];
  showCue();
  document.documentElement.removeAttribute("data-web-video");
  if (!video) return;
  video.pause();
  video.removeAttribute("src");
  video.load();
}

function setPaused(pause: boolean) {
  if (engine === "avplay") {
    const player = avplay();
    try {
      if (pause) player?.pause();
      else player?.play();
      av.paused = pause;
    } catch {
      // Not ready yet.
    }
    emit("status");
    return Promise.resolve();
  }
  if (!video) return Promise.resolve();
  if (pause) {
    video.pause();
    return Promise.resolve();
  }
  return video.play().catch(() => {});
}

/** The subset of mpv commands the app sends. */
export async function webRequest(command: unknown[]): Promise<unknown> {
  const target = video;
  if (!target) return null;
  const [name, a, b] = command;
  if (name === "cycle" && a === "pause") {
    await setPaused(!isPaused());
  } else if (name === "seek" && typeof a === "number") {
    pendingStart = null;
    const duration = currentDuration() || Infinity;
    const to = b === "absolute" ? a : currentTime() + a;
    seekTo(Math.max(0, Math.min(duration - 0.5, to)));
  } else if (name === "set_property" && a === "pause") {
    await setPaused(Boolean(b));
  } else if (name === "set_property" && a === "volume" && typeof b === "number") {
    target.volume = Math.max(0, Math.min(1, b / 100));
  } else if (name === "get_property" && a === "volume") {
    return Math.round(target.volume * 100);
  } else if (name === "set_property" && a === "mute") {
    target.muted = Boolean(b);
  } else if (name === "cycle" && a === "mute") {
    target.muted = !target.muted;
  } else if (name === "get_property" && a === "mute") {
    return target.muted;
  } else if (name === "set_property" && a === "speed" && typeof b === "number") {
    target.playbackRate = b;
    if (engine === "avplay") {
      try {
        avplay()?.setSpeed(b);
      } catch {
        // Live streams and some formats only play at normal speed.
      }
    }
  } else if (name === "get_property" && a === "speed") {
    return target.playbackRate;
  }
  return null;
}

// A TV app sent to the background has to give the decoder back, and take it again on return.
if (typeof document !== "undefined") {
  document.addEventListener("visibilitychange", () => {
    if (engine !== "avplay") return;
    const player = avplay();
    try {
      if (document.hidden) player?.suspend();
      else player?.restore();
    } catch {
      // Older firmware: pause instead.
      if (document.hidden) void setPaused(true);
    }
  });
}

export function webListenPlayer(handler: (event: PlayerEvent) => void) {
  playerHandlers.add(handler);
  return Promise.resolve(() => void playerHandlers.delete(handler));
}

export function webListenNext(handler: () => void) {
  nextHandlers.add(handler);
  return Promise.resolve(() => void nextHandlers.delete(handler));
}
