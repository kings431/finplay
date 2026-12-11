import { useEffect, useRef, useState } from "react";
import { useCached } from "../cache";
import { usePlayback } from "../playback";
import { useSession } from "../session";
import { loadSettings } from "../settings";
import type { BaseItem } from "../types";

/** The YouTube id in a watch, short or embed address. */
export function youtubeId(url: string | undefined) {
  if (!url) return null;
  const match = /(?:youtube(?:-nocookie)?\.com\/(?:watch\?(?:.*&)?v=|embed\/|shorts\/)|youtu\.be\/)([\w-]{11})/.exec(url);
  return match ? match[1] : null;
}

/** Whose trailer an item shows: an episode or season shows its series'. */
function trailerSubject(item: BaseItem | undefined) {
  if (!item) return null;
  if (item.Type === "Movie" || item.Type === "Series") return item.Id;
  if ((item.Type === "Episode" || item.Type === "Season") && item.SeriesId) return item.SeriesId;
  return null;
}

type State = "waiting" | "playing" | "done";

/** Seconds of trailer that play unseen, until YouTube's own pause button fades. */
const SETTLE_SECONDS = 4;
/** Seconds before the end it fades out, ahead of YouTube's end screen. */
const END_SECONDS = 2;

/**
 * After focus has rested on a title for `delay`, its trailer starts loading; it fades in
 * over the backdrop a few seconds into playback, once YouTube has hidden its own controls.
 * The video stays invisible until YouTube says it's playing, so a trailer that can't
 * be embedded (or a TV that can't reach YouTube) just leaves the picture as it was.
 */
export function TrailerPreview({ item, delay = 2000 }: { item?: BaseItem; delay?: number }) {
  const { client } = useSession();
  const { busy, active } = usePlayback();
  const mode = loadSettings().trailerPreviews;
  const subject = mode === "off" ? null : trailerSubject(item);
  const [armed, setArmed] = useState(false);
  const [state, setState] = useState<State>("waiting");
  const frame = useRef<HTMLIFrameElement>(null);

  useEffect(() => {
    setArmed(false);
    setState("waiting");
    if (!subject) return;
    const timer = window.setTimeout(() => setArmed(true), delay);
    return () => window.clearTimeout(timer);
  }, [subject, delay]);

  // Only asked for once focus has rested, so skimming a row costs nothing.
  const details = useCached(client && subject && armed ? `tv:item:${subject}` : null, () => client!.item(subject!));
  const video = youtubeId(details.data?.RemoteTrailers?.find((trailer) => youtubeId(trailer.Url))?.Url);

  useEffect(() => {
    if (!video) return;
    // YouTube draws its pause button over the first seconds of playback and its
    // "more videos" wall at the end; the trailer is only shown in between.
    let startedAt: number | null = null;
    const pause = () => frame.current?.contentWindow?.postMessage(JSON.stringify({ event: "command", func: "pauseVideo", args: [] }), "*");
    let length = 0;
    const onMessage = (event: MessageEvent) => {
      if (!frame.current || event.source !== frame.current.contentWindow) return;
      let data: { event?: string; info?: unknown } | null = null;
      try {
        data = typeof event.data === "string" ? JSON.parse(event.data) : event.data;
      } catch {
        return;
      }
      if (!data) return;
      if (data.event === "onError") return setState("done");
      const info = data.info as { playerState?: number; currentTime?: number; duration?: number } | number | null | undefined;
      const details = info && typeof info === "object" ? info : {};
      const playerState = typeof info === "number" && data.event === "onStateChange" ? info : details.playerState;
      if (details.duration) length = details.duration;
      if (playerState === 0) return setState("done");
      const time = details.currentTime;
      if (time === undefined) return;
      if (startedAt === null) startedAt = time;
      if (length && length - time < END_SECONDS) {
        pause();
        return setState("done");
      }
      if (time - startedAt >= SETTLE_SECONDS) setState((current) => (current === "done" ? current : "playing"));
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, [video]);

  // Something else is starting or playing: the trailer gets out of the way.
  if (!armed || !video || busy || active) return null;
  const params = new URLSearchParams({
    autoplay: "1",
    mute: mode === "sound" ? "0" : "1",
    controls: "0",
    disablekb: "1",
    fs: "0",
    iv_load_policy: "3",
    modestbranding: "1",
    playsinline: "1",
    rel: "0",
    enablejsapi: "1",
  });
  if (/^https?:/.test(location.origin)) params.set("origin", location.origin);
  return (
    <div className={`trailer${state === "playing" ? " is-playing" : ""}`} aria-hidden="true">
      <iframe
        ref={frame}
        key={video}
        title="Trailer"
        tabIndex={-1}
        src={`https://www.youtube-nocookie.com/embed/${video}?${params}`}
        allow="autoplay; encrypted-media"
        onLoad={() => frame.current?.contentWindow?.postMessage(JSON.stringify({ event: "listening", id: 1, channel: "widget" }), "*")}
      />
    </div>
  );
}
