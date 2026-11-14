/**
 * Samsung's native player (webapis.avplay). It decodes in hardware straight to
 * the video plane under the page, so it copes with what the TV's browser
 * <video> struggles with: live MPEG-TS from tuners and IPTV, MKV, HEVC and 4K,
 * AC3/EAC3, without the web engine holding frames in memory.
 *
 * `webapis.js` comes from the TV itself (added to index.html by the TV build);
 * anywhere else `avplay()` is null and the browser player is used.
 */

export type AVPlayTrack = { index: number; type: "AUDIO" | "VIDEO" | "TEXT" | string; extra_info: string };

export type AVPlayListener = {
  onbufferingstart?: () => void;
  onbufferingprogress?: (percent: number) => void;
  onbufferingcomplete?: () => void;
  oncurrentplaytime?: (ms: number) => void;
  onstreamcompleted?: () => void;
  onerror?: (type: string) => void;
  onevent?: (type: string, data: string) => void;
};

export type AVPlay = {
  open(url: string): void;
  close(): void;
  prepareAsync(success: () => void, error: (error: unknown) => void): void;
  play(): void;
  pause(): void;
  stop(): void;
  seekTo(ms: number, success?: () => void, error?: (error: unknown) => void): void;
  getState(): "NONE" | "IDLE" | "READY" | "PLAYING" | "PAUSED" | string;
  getCurrentTime(): number;
  getDuration(): number;
  setListener(listener: AVPlayListener): void;
  setDisplayRect(x: number, y: number, width: number, height: number): void;
  setDisplayMethod(method: string): void;
  setStreamingProperty(name: string, value: string): void;
  setSpeed(speed: number): void;
  getTotalTrackInfo(): AVPlayTrack[];
  getCurrentStreamInfo(): AVPlayTrack[];
  setSelectTrack(type: string, index: number): void;
  suspend(): void;
  restore(url?: string, resumeMs?: number, prepare?: boolean): void;
};

const ENGINE_KEY = "finplay.tvEngine";

export function avplay(): AVPlay | null {
  try {
    return (window as unknown as { webapis?: { avplay?: AVPlay } }).webapis?.avplay ?? null;
  } catch {
    return null;
  }
}

/** "native" (AVPlay, the default on a TV) or "browser" (<video>), from TV settings. */
export function tvEngine(): "native" | "browser" {
  try {
    return localStorage.getItem(ENGINE_KEY) === "browser" ? "browser" : "native";
  } catch {
    return "native";
  }
}

export function setTvEngine(engine: "native" | "browser") {
  try {
    localStorage.setItem(ENGINE_KEY, engine);
  } catch {
    // Private storage: the default stays.
  }
}

const LIVE_KEY = "finplay.tvLive";

/** How live TV reaches the TV: "server" has Jellyfin repackage it as HLS (steady
 * timing, re-encoded audio, rides out a source that stalls or repeats);
 * "direct" passes the tuner's stream through untouched. */
export function tvLiveMode(): "server" | "direct" {
  try {
    return localStorage.getItem(LIVE_KEY) === "direct" ? "direct" : "server";
  } catch {
    return "server";
  }
}

export function setTvLiveMode(mode: "server" | "direct") {
  try {
    localStorage.setItem(LIVE_KEY, mode);
  } catch {
    // Private storage: the default stays.
  }
}

/** The <object> AVPlay draws through. It has to exist and cover the screen. */
export function avplayObject() {
  let object = document.getElementById("av-player") as HTMLObjectElement | null;
  if (object) return object;
  object = document.createElement("object");
  object.id = "av-player";
  object.type = "application/avplayer";
  object.className = "av-player";
  document.body.insertBefore(object, document.body.firstChild);
  return object;
}

/** The track's language from AVPlay's JSON extra info, if it says. */
export function trackLanguage(track: AVPlayTrack) {
  try {
    const info = JSON.parse(track.extra_info) as { language?: string; track_lang?: string };
    return info.language ?? info.track_lang ?? "";
  } catch {
    return "";
  }
}
