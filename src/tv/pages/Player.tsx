import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { usePlayback, usePlaybackClock } from "../../playback";
import { audioStreams, episodeCode, formatClock, streamLabel, subtitleStreams, ticksToSeconds } from "../../media";
import { playerRequest } from "../../player";
import { webNextTitle, webPlayNext, webSegment } from "../../webplayer";
import type { BaseItem } from "../../types";
import { enterRow, focusElement } from "../nav";
import { hasLineup, neighbour, setLastChannel, setLineup } from "../lineup";
import { useSession } from "../../session";
import { diag } from "../diag";
import { Spinner } from "../ui";
import { useCached } from "../../cache";
import type { Auth } from "../../jellyfin";
import { trickplayFrame, trickplaySource, trickplayTileUrl, type TrickplaySource } from "../../trickplay";

/** Controls fade after this long untouched while playing. */
const HIDE_MS = 5000;
/** Remote presses this close together count as one scrub; the seek happens when they stop. */
const COMMIT_MS = 900;
const EXIT_MS = 3000;

const timeOfDay = () => new Date().toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });

function titles(item: BaseItem) {
  if (item.Type === "Episode") return { title: item.SeriesName ?? item.Name, sub: `${episodeCode(item)} · ${item.Name}` };
  if (item.Type === "TvChannel") return { title: item.CurrentProgram?.Name ?? item.Name, sub: [item.ChannelNumber, item.Name].filter(Boolean).join(" · ") };
  return { title: item.Name, sub: [item.ProductionYear, item.OfficialRating].filter(Boolean).join(" · ") };
}

export function Player() {
  const { active, busy, stop, togglePause, seek, changeStreams, play } = usePlayback();
  const { position, duration, paused, finished } = usePlaybackClock();
  const [shown, setShown] = useState(true);
  const [menu, setMenu] = useState<"audio" | "subtitles" | null>(null);
  const [scrub, setScrub] = useState<number | null>(null);
  const [note, setNote] = useState("");
  const [started, setStarted] = useState(false);
  const [clock, setClock] = useState(timeOfDay);
  const hideTimer = useRef(0);
  const commitTimer = useRef(0);
  const noteTimer = useRef(0);
  const exitArmed = useRef(0);
  const lastPress = useRef({ at: 0, count: 0 });
  const bar = useRef<HTMLButtonElement>(null);
  const live = active?.item.Type === "TvChannel";

  // Live values for the key handler, which is installed once.
  const state = useRef({ shown, menu, scrub, position, duration, paused, live, finished });
  state.current = { shown, menu, scrub, position, duration, paused, live, finished };

  useEffect(() => {
    const timer = window.setInterval(() => setClock(timeOfDay()), 20_000);
    return () => window.clearInterval(timer);
  }, []);

  useEffect(() => {
    setStarted(false);
    setScrub(null);
    setMenu(null);
  }, [active?.playSessionId]);
  useEffect(() => {
    if (!started && (position > 0.3 || (paused && duration > 0))) setStarted(true);
  }, [started, position, paused, duration]);

  const wake = useCallback(() => {
    setShown(true);
    window.clearTimeout(hideTimer.current);
    hideTimer.current = window.setTimeout(() => {
      const now = state.current;
      if (!now.paused && !now.menu && now.scrub === null) setShown(false);
    }, HIDE_MS);
  }, []);

  const say = useCallback((text: string, ms = 2500) => {
    setNote(text);
    window.clearTimeout(noteTimer.current);
    noteTimer.current = window.setTimeout(() => setNote(""), ms);
  }, []);

  const commit = useCallback(() => {
    window.clearTimeout(commitTimer.current);
    const target = state.current.scrub;
    if (target === null) return;
    setScrub(null);
    void seek(target);
  }, [seek]);

  const nudge = useCallback(
    (direction: 1 | -1) => {
      const now = state.current;
      if (now.live || now.duration <= 0) return;
      // Holding or tapping fast speeds up: 10s, then 30s, then a minute a press.
      const at = performance.now();
      const run = at - lastPress.current.at < 450 ? lastPress.current.count + 1 : 0;
      lastPress.current = { at, count: run };
      const step = run > 12 ? 60 : run > 4 ? 30 : 10;
      const from = now.scrub ?? now.position;
      const target = Math.max(0, Math.min(now.duration - 1, from + direction * step));
      setScrub(target);
      window.clearTimeout(commitTimer.current);
      commitTimer.current = window.setTimeout(commit, COMMIT_MS);
      wake();
      if (document.activeElement !== bar.current) focusElement(bar.current);
    },
    [commit, wake],
  );

  const { client } = useSession();
  /** The channel last asked for while it's still tuning, so quick presses keep stepping from it. */
  const pendingZap = useRef<string | null>(null);
  useEffect(() => {
    if (!busy) pendingZap.current = null;
  }, [busy]);
  const zap = useCallback(
    async (step: number) => {
      if (!active || active.item.Type !== "TvChannel") return;
      // Started from Home, another device or a game: step through every channel.
      if (!hasLineup() && client) {
        say("Loading channels…");
        setLineup((await client.liveChannels()).Items ?? []);
      }
      const from = pendingZap.current ?? active.item.Id;
      const next = neighbour(from, step);
      diag("zap", `${step > 0 ? "up" : "down"} → ${next?.Name ?? "none"}`);
      if (!next || next.Id === from) return;
      pendingZap.current = next.Id;
      setLastChannel(next.Id);
      say(`${next.ChannelNumber ? `${next.ChannelNumber} · ` : ""}${next.Name}`);
      void play(next, { fromStart: true, local: true, returnTo: active.returnTo ?? "/livetv" });
    },
    [active, play, say, client],
  );

  useEffect(() => {
    wake();
    focusElement(bar.current);
    return () => {
      window.clearTimeout(hideTimer.current);
      window.clearTimeout(commitTimer.current);
      window.clearTimeout(noteTimer.current);
    };
  }, [wake]);

  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      const key = event.key;
      const now = state.current;
      const consume = () => {
        event.preventDefault();
        event.stopImmediatePropagation();
      };
      const back = key === "GoBack" || key === "Escape" || key === "BrowserBack" || key === "Backspace";
      if (now.menu) {
        // Arrows and Enter go to the menu (nav.ts keeps focus inside it).
        if (back) {
          consume();
          setMenu(null);
          requestAnimationFrame(() => focusElement(bar.current));
        }
        wake();
        return;
      }
      if (back) {
        consume();
        if (now.scrub !== null) {
          window.clearTimeout(commitTimer.current);
          setScrub(null);
          return;
        }
        if (now.finished || performance.now() < exitArmed.current) {
          void stop();
          return;
        }
        exitArmed.current = performance.now() + EXIT_MS;
        say("Press Back again to stop", EXIT_MS);
        wake();
        return;
      }
      switch (key) {
        case "MediaPlayPause":
          consume();
          commit();
          void togglePause();
          wake();
          return;
        case "MediaPlay":
        case "MediaPause":
          consume();
          void playerRequest(["set_property", "pause", key === "MediaPause"]);
          wake();
          return;
        case "MediaStop":
          consume();
          void stop();
          return;
        case "MediaFastForward":
        case "MediaRewind":
          consume();
          nudge(key === "MediaFastForward" ? 1 : -1);
          return;
        case "ChannelUp":
        case "ChannelDown":
        case "MediaTrackNext":
        case "MediaTrackPrevious":
          consume();
          if (now.live) void zap(key === "ChannelUp" || key === "MediaTrackNext" ? 1 : -1);
          else if (key === "MediaTrackNext" && webNextTitle()) webPlayNext();
          return;
      }
      const onBar = document.activeElement === bar.current;
      const onPrompt = Boolean(document.activeElement?.closest("[data-prompt]"));
      if (!now.shown) {
        if (onPrompt && key === "Enter") return;
        consume();
        if ((key === "ArrowLeft" || key === "ArrowRight") && !now.live) nudge(key === "ArrowRight" ? 1 : -1);
        else if (key === "Enter") {
          void togglePause();
          wake();
          focusElement(bar.current);
        } else {
          wake();
          if (!onPrompt) focusElement(bar.current);
        }
        return;
      }
      if (onBar && (key === "ArrowLeft" || key === "ArrowRight") && !now.live) {
        consume();
        nudge(key === "ArrowRight" ? 1 : -1);
        return;
      }
      if (onBar && key === "ArrowDown") {
        consume();
        enterRow(document.querySelector(".player .transport"));
        wake();
        return;
      }
      if (onBar && key === "Enter") {
        consume();
        if (now.scrub !== null) commit();
        else void togglePause();
        wake();
        return;
      }
      wake();
    }
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [wake, commit, nudge, say, stop, togglePause, zap]);

  // Subtitles move up out of the controls' way.
  useEffect(() => {
    document.documentElement.toggleAttribute("data-osd-shown", shown);
    return () => document.documentElement.removeAttribute("data-osd-shown");
  }, [shown]);

  // Paused keeps the controls up.
  useEffect(() => {
    if (paused) {
      setShown(true);
      window.clearTimeout(hideTimer.current);
    } else wake();
  }, [paused, wake]);

  const segment = live || !active ? null : webSegment(position);
  const nextTitle = live || !active ? "" : webNextTitle();
  const showNext = Boolean(nextTitle) && (segment?.type === "Outro" || (duration > 0 && duration - position < 30));
  const skip = segment && segment.type !== "Outro" && !showNext ? segment : null;
  // A prompt that appears takes the remote, so OK plays next or skips rather than pausing.
  const promptKey = showNext ? `next:${nextTitle}` : skip ? `skip:${skip.type}:${skip.end}` : "";
  const prompt = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (!promptKey || state.current.menu || state.current.scrub !== null) return;
    focusElement(prompt.current);
  }, [promptKey]);

  // Scrub previews: the title as Jellyfin describes it in full, since cards and
  // lists leave the trickplay layout out.
  const itemId = active && !live ? active.item.Id : null;
  const described = useCached(client && itemId && !active?.item.Trickplay ? `tv:item:${itemId}` : null, () => client!.item(itemId!));
  const trickItem = active?.item.Trickplay ? active.item : described.data;
  const preview = useMemo(
    () => (active && trickItem && trickItem.Id === active.item.Id ? trickplaySource(trickItem, active.mediaSourceId, ticksToSeconds(active.baseTicks)) : null),
    [active, trickItem],
  );
  // The first sheet is fetched ahead, so the first scrub has a picture straight away.
  useEffect(() => {
    if (!preview || !client) return;
    new Image().src = trickplayTileUrl(client.auth, preview, trickplayFrame(preview, position).tile);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [preview, client]);

  if (!active) return <div className="player">{busy ? <Spinner /> : null}</div>;

  const { title, sub } = titles(active.item);
  const program = live ? active.item.CurrentProgram : undefined;
  const shownTime = scrub ?? position;
  const loading = busy || !started;
  const nextIn = duration > 0 ? Math.max(0, Math.ceil(duration - position)) : 0;
  const streams = active.streams ?? [];
  const audio = audioStreams(streams);
  const subs = subtitleStreams(streams);

  let fraction = duration > 0 ? shownTime / duration : 0;
  let left = formatClock(shownTime);
  let right = duration > 0 ? `-${formatClock(Math.max(0, duration - shownTime))}` : "";
  if (program?.StartDate && program.EndDate) {
    const start = Date.parse(program.StartDate);
    const end = Date.parse(program.EndDate);
    fraction = end > start ? Math.min(1, Math.max(0, (Date.now() - start) / (end - start))) : 0;
    left = new Date(start).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
    right = new Date(end).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  } else if (live) {
    fraction = 0;
    right = "";
  }

  return (
    <div className={`player${shown ? " osd-on" : ""}`}>
      {loading ? <Spinner label={live ? "Tuning…" : "Loading…"} /> : null}
      {note ? <div className="player-note">{note}</div> : null}
      {paused && !shown ? <div className="paused-badge">❚❚</div> : null}

      <div className="osd-top" aria-hidden={!shown}>
        <div>
          <h1>{title}</h1>
          <p>{sub}</p>
        </div>
        <span className="osd-clock">{clock}</span>
      </div>

      <div className="prompts" data-prompt>
        {skip ? (
          <button ref={prompt} key={promptKey} className="btn btn-primary" onClick={() => void seek(skip.end)}>
            Skip {skip.type === "Recap" ? "recap" : skip.type === "Preview" ? "preview" : "intro"}
          </button>
        ) : null}
        {showNext ? (
          <button ref={prompt} key={promptKey} className="btn btn-primary up-next" onClick={() => webPlayNext()}>
            <span className="up-next-label">Up next{nextIn > 0 ? ` · ${nextIn >= 60 ? formatClock(nextIn) : `${nextIn}s`}` : ""}</span>
            <span>{nextTitle} ›</span>
          </button>
        ) : null}
      </div>

      <div className="osd-bottom" aria-hidden={!shown}>
        <button ref={bar} className={`bar${live ? " live" : ""}`} aria-label={live ? "Live" : "Position"}>
          <span className="bar-fill" style={{ width: `${fraction * 100}%` }} />
          {scrub !== null && preview && client ? <ScrubThumb auth={client.auth} source={preview} time={scrub} at={fraction} /> : null}
          {scrub !== null ? <span className="bar-scrub" style={{ left: `${fraction * 100}%` }}>{formatClock(scrub)}</span> : null}
        </button>
        <div className="bar-times">
          <span>{live ? <em className="live-dot">LIVE</em> : null}{left}</span>
          <span>{right}</span>
        </div>
        <div className="transport" data-row>
          <button className="btn" onClick={() => void togglePause()}>
            {paused ? "▶ Play" : "❚❚ Pause"}
          </button>
          {live ? (
            <>
              <button className="btn" onClick={() => void zap(-1)}>
                ‹ Channel
              </button>
              <button className="btn" onClick={() => void zap(1)}>
                Channel ›
              </button>
            </>
          ) : (
            <>
              <button className="btn" onClick={() => void seek(Math.max(0, position - 10))}>
                ↺ 10s
              </button>
              <button className="btn" onClick={() => void seek(Math.min(duration - 1, position + 30))}>
                30s ↻
              </button>
            </>
          )}
          {audio.length > 1 ? (
            <button className="btn" onClick={() => setMenu("audio")}>
              Audio
            </button>
          ) : null}
          {subs.length ? (
            <button className="btn" onClick={() => setMenu("subtitles")}>
              Subtitles{(active.subtitleIndex ?? -1) >= 0 ? " ✓" : ""}
            </button>
          ) : null}
          {nextTitle ? (
            <button className="btn" onClick={() => webPlayNext()}>
              Next ›
            </button>
          ) : null}
          <span className="transport-badge">{active.badge}</span>
        </div>
      </div>

      {menu ? (
        <Menu
          title={menu === "audio" ? "Audio" : "Subtitles"}
          options={
            menu === "audio"
              ? audio.map((stream) => ({ key: stream.Index, label: streamLabel(stream), on: stream.Index === active.audioIndex }))
              : [{ key: -1, label: "Off", on: (active.subtitleIndex ?? -1) < 0 }, ...subs.map((stream) => ({ key: stream.Index, label: streamLabel(stream), on: stream.Index === active.subtitleIndex }))]
          }
          onPick={(index) => {
            setMenu(null);
            void changeStreams(menu === "audio" ? { audio: index } : { subtitle: index });
            requestAnimationFrame(() => focusElement(bar.current));
          }}
        />
      ) : null}
    </div>
  );
}

function Menu({ title, options, onPick }: { title: string; options: { key: number; label: string; on: boolean }[]; onPick: (key: number) => void }) {
  const list = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const current = list.current?.querySelector<HTMLElement>('[aria-checked="true"]') ?? list.current?.querySelector<HTMLElement>("button");
    focusElement(current);
  }, []);
  return (
    <div className="menu" data-layer ref={list}>
      <h2>{title}</h2>
      <div className="menu-list" data-scroll>
        <div className="menu-items">
        {options.map((option) => (
          <button key={option.key} role="menuitemradio" aria-checked={option.on} className={`menu-item${option.on ? " on" : ""}`} onClick={() => onPick(option.key)}>
            <span className="menu-check">{option.on ? "✓" : ""}</span>
            {option.label}
          </button>
        ))}
        </div>
      </div>
    </div>
  );
}

/** Shown width of a scrub preview, in CSS pixels; its height follows the frame's shape. */
const THUMB_WIDTH = 384;

/** The frame at `time`, cut out of Jellyfin's tile sheet with a background offset. */
function ScrubThumb({ auth, source, time, at }: { auth: Auth; source: TrickplaySource; time: number; at: number }) {
  const { info } = source;
  const frame = trickplayFrame(source, time);
  const scale = THUMB_WIDTH / info.Width;
  const height = Math.round(info.Height * scale);
  return (
    <span className="bar-thumb" style={{ left: `clamp(${THUMB_WIDTH / 2}px, ${at * 100}%, calc(100% - ${THUMB_WIDTH / 2}px))`, width: THUMB_WIDTH, height }}>
      <span
        style={{
          backgroundImage: `url("${trickplayTileUrl(auth, source, frame.tile)}")`,
          backgroundSize: `${info.TileWidth * THUMB_WIDTH}px ${info.TileHeight * height}px`,
          backgroundPosition: `${-frame.column * THUMB_WIDTH}px ${-frame.row * height}px`,
        }}
      />
    </span>
  );
}
