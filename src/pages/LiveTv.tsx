import { useEffect, useMemo, useRef, useState } from "react";
import { useSearchParams } from "react-router-dom";
import { useCached } from "../cache";
import { IconPlay } from "../icons";
import { primaryUrl, thumbUrl, tile } from "../media";
import { previewSupported, useLivePreview, type PreviewState } from "../livePreview";
import { usePlayback } from "../playback";
import { useClient, useSession } from "../session";
import { Hockey } from "./Hockey";
import type { BaseItem } from "../types";

const PX_PER_MINUTE = 6;
const GUIDE_HOURS = 6;
/** Matches `.guide-row` height in styles.css. */
const GUIDE_ROW = 64;
const GUIDE_BUFFER = 8;
const CATEGORIES = [
  { id: "all", label: "All", match: () => true },
  { id: "movies", label: "Movies", match: (program?: BaseItem) => program?.IsMovie === true },
  { id: "series", label: "Shows", match: (program?: BaseItem) => program?.IsSeries === true },
  { id: "sports", label: "Sports", match: (program?: BaseItem) => program?.IsSports === true },
  { id: "news", label: "News", match: (program?: BaseItem) => program?.IsNews === true },
  { id: "kids", label: "Kids", match: (program?: BaseItem) => program?.IsKids === true },
] as const;

function useNow(intervalMs: number) {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), intervalMs);
    return () => window.clearInterval(timer);
  }, [intervalMs]);
  return now;
}

const clock = (stamp?: string) => (stamp ? new Date(stamp).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }) : "");

function progressOf(program: BaseItem | undefined, now: number) {
  if (!program?.StartDate || !program.EndDate) return 0;
  const start = Date.parse(program.StartDate);
  const end = Date.parse(program.EndDate);
  return end > start ? Math.min(100, Math.max(0, ((now - start) / (end - start)) * 100)) : 0;
}

export function LiveTv() {
  const client = useClient();
  // The guide is the better starting point. Leaving a stream comes back with where it was left in the address.
  const [params] = useSearchParams();
  const [tab, setTab] = useState<"now" | "guide" | "hockey">(() => {
    const wanted = params.get("tab");
    return wanted === "now" || wanted === "hockey" ? wanted : "guide";
  });
  const [category, setCategory] = useState<(typeof CATEGORIES)[number]["id"]>(() => CATEGORIES.find((entry) => entry.id === params.get("cat"))?.id ?? "all");
  /** Where leaving a stream returns to: this tab, and what was chosen on it. */
  const back = (view: Record<string, string> = {}) => `/livetv?${new URLSearchParams({ tab, ...(tab === "now" ? { cat: category } : {}), ...view })}`;
  const { data, error, loading } = useCached("livetv:channels", async () => (await client.liveChannels()).Items ?? [], { maxAge: 60_000 });
  const channels = data ?? [];
  const matcher = CATEGORIES.find((entry) => entry.id === category)!.match;

  return (
    <div className="page">
      <header className="page-head">
        <div>
          <h1>Live TV</h1>
          <p>{channels.length ? `${channels.length} channels` : "Channels from your Jellyfin tuners"}</p>
        </div>
        <div className="chips">
          <button className={tab === "guide" ? "on" : ""} onClick={() => setTab("guide")}>
            Guide
          </button>
          <button className={tab === "now" ? "on" : ""} onClick={() => setTab("now")}>
            On now
          </button>
          <button className={tab === "hockey" ? "on" : ""} onClick={() => setTab("hockey")}>
            Hockey
          </button>
        </div>
      </header>
      {error ? <p className="empty">{error}</p> : null}
      {loading && !data ? <p className="empty">Loading channels…</p> : null}
      {data && channels.length === 0 ? <p className="empty">No channels yet. An admin can add a tuner and guide data under Dashboard → Live TV.</p> : null}
      {channels.length && tab === "now" ? (
        <>
          <div className="chips">
            {CATEGORIES.map((entry) => {
              const count = channels.filter((channel) => entry.match(channel.CurrentProgram)).length;
              return (
                <button key={entry.id} className={category === entry.id ? "on" : ""} onClick={() => setCategory(entry.id)} disabled={entry.id !== "all" && count === 0}>
                  {entry.label}
                  <small className="chip-count">{count}</small>
                </button>
              );
            })}
          </div>
          <OnNow channels={channels.filter((channel) => matcher(channel.CurrentProgram))} grouped={category === "all"} returnTo={back()} />
        </>
      ) : null}
      {channels.length && tab === "guide" ? <Guide channels={channels} back={back} initial={{ hours: params.get("hours"), top: params.get("top"), left: params.get("left") }} /> : null}
      {channels.length && tab === "hockey" ? <Hockey channels={channels} initial={{ week: params.get("week"), day: params.get("day") }} back={back} /> : null}
    </div>
  );
}

/** Where a channel's current programme is shown on "On now", first match wins. */
const GROUPS = [
  { id: "sports", label: "Sports", match: CATEGORIES[3].match },
  { id: "news", label: "News", match: CATEGORIES[4].match },
  { id: "kids", label: "Kids", match: CATEGORIES[5].match },
  { id: "movies", label: "Movies", match: CATEGORIES[1].match },
  { id: "series", label: "Shows", match: CATEGORIES[2].match },
  { id: "other", label: "Everything else", match: () => true },
] as const;

function timeLeft(program: BaseItem | undefined, now: number) {
  const end = Date.parse(program?.EndDate ?? "");
  if (!Number.isFinite(end) || end <= now) return "";
  const minutes = Math.max(1, Math.round((end - now) / 60_000));
  return minutes >= 60 ? `${Math.floor(minutes / 60)}h ${String(minutes % 60).padStart(2, "0")}m left` : `${minutes}m left`;
}

function OnNow({ channels, grouped, returnTo }: { channels: BaseItem[]; grouped: boolean; returnTo: string }) {
  const now = useNow(30_000);
  if (!channels.length) return <p className="empty">Nothing in this category is on right now.</p>;
  if (!grouped) return <LiveTiles channels={channels} now={now} returnTo={returnTo} />;
  const sections = GROUPS.map((group) => ({ ...group, channels: [] as BaseItem[] }));
  for (const channel of channels) sections.find((group) => group.match(channel.CurrentProgram))?.channels.push(channel);
  return (
    <>
      {sections
        .filter((group) => group.channels.length)
        .map((group) => (
          <section key={group.id} className="onair-group">
            <h2>
              {group.label}
              <small>{group.channels.length}</small>
            </h2>
            {/* Games of one league sit together, so the NHL slate isn't scattered between the NFL's. */}
            <LiveTiles
              channels={group.id === "sports" ? [...group.channels].sort((a, b) => (a.CurrentProgram?.Name ?? "").localeCompare(b.CurrentProgram?.Name ?? "")) : group.channels}
              now={now}
              returnTo={returnTo}
            />
          </section>
        ))}
    </>
  );
}

function LiveTiles({ channels, now, returnTo }: { channels: BaseItem[]; now: number; returnTo: string }) {
  const session = useSession();
  const { play, busy } = usePlayback();
  return (
    <div className="onair-tiles">
      {channels.map((channel) => {
        const program = channel.CurrentProgram;
        const logo = primaryUrl(session, channel);
        const left = timeLeft(program, now);
        return (
          <button key={channel.Id} className="onair-tile" disabled={busy} onClick={() => void play(channel, { fromStart: true, returnTo })}>
            <span className="onair-logo" style={{ background: tile(channel.Name) }}>
              {logo ? <img src={logo} alt="" loading="lazy" decoding="async" /> : <b>{channel.ChannelNumber ?? channel.Name.slice(0, 3)}</b>}
              <span className="onair-play">
                <IconPlay size={18} />
              </span>
            </span>
            <span className="onair-copy">
              <strong>{program?.Name ?? channel.Name}</strong>
              <small>{[channel.ChannelNumber ? `${channel.ChannelNumber} ${channel.Name}` : channel.Name, program ? `${clock(program.StartDate)} – ${clock(program.EndDate)}` : ""].filter(Boolean).join(" · ")}</small>
              {program ? (
                <span className="onair-progress">
                  <span className="onair-bar">
                    <span style={{ width: `${progressOf(program, now)}%` }} />
                  </span>
                  {left ? <em>{left}</em> : null}
                </span>
              ) : null}
            </span>
          </button>
        );
      })}
    </div>
  );
}

function GuidePreview({
  aimed,
  programs,
  state,
  video,
  now,
  enabled,
}: {
  aimed: { channel: BaseItem; program?: BaseItem } | null;
  programs: BaseItem[] | undefined;
  state: PreviewState;
  video: ReturnType<typeof useLivePreview>["props"];
  now: number;
  enabled: boolean;
}) {
  const session = useSession();
  if (!aimed) return <div className="gp gp-idle">Point at a channel to see what's on{enabled ? "" : " (live preview is off)"}.</div>;
  const { channel } = aimed;
  const program = aimed.program ?? channel.CurrentProgram;
  const art = program ? thumbUrl(session, program) ?? primaryUrl(session, program) : undefined;
  const logo = primaryUrl(session, channel);
  const airing = Boolean(program && Date.parse(program.StartDate ?? "") <= now && Date.parse(program.EndDate ?? "") > now);
  const ends = Date.parse(program?.EndDate ?? "");
  const next = programs?.find((entry) => Date.parse(entry.StartDate ?? "") >= ends - 1000 && entry.Id !== program?.Id);
  return (
    <div className="gp">
      <div className="gp-screen" style={{ background: tile(channel.Name) }}>
        {art ? <img src={art} alt="" /> : logo ? <img className="gp-logo" src={logo} alt="" /> : <b>{channel.ChannelNumber ?? channel.Name.slice(0, 3)}</b>}
        <video className={`gp-video${state === "playing" ? " on" : ""}`} {...video} />
        {state === "playing" ? <span className="gp-live">LIVE</span> : null}
        {state === "loading" ? <span className="gp-status">Tuning in…</span> : null}
        {state === "error" ? <span className="gp-status">Preview unavailable</span> : null}
      </div>
      <div className="gp-copy">
        <small>{[channel.ChannelNumber, channel.Name].filter(Boolean).join(" ")}</small>
        <h3>{program?.Name ?? channel.Name}</h3>
        {program?.EpisodeTitle ? <p className="gp-episode">{program.EpisodeTitle}</p> : null}
        {program ? (
          <p className="gp-time">
            {clock(program.StartDate)} – {clock(program.EndDate)}
            {airing ? ` · ${timeLeft(program, now)}` : ""}
          </p>
        ) : null}
        {airing ? (
          <span className="gp-bar">
            <span style={{ width: `${progressOf(program, now)}%` }} />
          </span>
        ) : null}
        {program?.Overview ? <p className="gp-overview">{program.Overview}</p> : null}
        {next ? (
          <p className="gp-next">
            <b>Next</b> {next.Name} · {clock(next.StartDate)}
          </p>
        ) : null}
      </div>
    </div>
  );
}

function Guide({
  channels,
  back,
  initial,
}: {
  channels: BaseItem[];
  /** Where leaving a stream returns to, given how the guide is scrolled. */
  back: (view: Record<string, string>) => string;
  initial: { hours: string | null; top: string | null; left: string | null };
}) {
  const client = useClient();
  const session = useSession();
  const { play, busy } = usePlayback();
  const now = useNow(60_000);
  const scroller = useRef<HTMLDivElement>(null);
  const [offsetHours, setOffsetHours] = useState(() => {
    const hours = Number(initial.hours);
    return Number.isInteger(hours) && hours >= 0 && hours <= 7 * 24 ? hours : 0;
  });
  // Coming back from a stream puts the guide where it was left, not at the top of "now".
  useEffect(() => {
    const element = scroller.current;
    if (!element) return;
    element.scrollTop = Number(initial.top) || 0;
    element.scrollLeft = Number(initial.left) || 0;
  }, []);
  const leaving = () =>
    back({ hours: String(offsetHours), top: String(Math.round(scroller.current?.scrollTop ?? 0)), left: String(Math.round(scroller.current?.scrollLeft ?? 0)) });
  // What the pointer or remote is on, shown in the preview above the grid.
  const canPreview = previewSupported();
  const [previewOn, setPreviewOn] = useState(() => canPreview && localStorage.getItem("finplay.guidePreview") !== "off");
  const [aimed, setAimed] = useState<{ channel: BaseItem; program?: BaseItem } | null>(null);
  const preview = useLivePreview(client, aimed?.channel.Id ?? null, previewOn);
  const aim = (channel: BaseItem, program?: BaseItem) =>
    setAimed((current) => (current?.channel.Id === channel.Id && current.program?.Id === program?.Id ? current : { channel, program }));
  // The preview gives its tuner back first, so it can't be what makes the real stream fail.
  const watch = async (channel: BaseItem) => {
    await preview.stop();
    void play(channel, { fromStart: true, returnTo: leaving() });
  };
  const start = useMemo(() => {
    const date = new Date();
    date.setMinutes(date.getMinutes() < 30 ? 0 : 30, 0, 0);
    date.setHours(date.getHours() + offsetHours);
    return date;
  }, [offsetHours]);
  const end = useMemo(() => new Date(start.getTime() + GUIDE_HOURS * 3_600_000), [start]);
  const ids = useMemo(() => channels.map((channel) => channel.Id), [channels]);
  // Only rows near the viewport are rendered; big lineups have hundreds of
  // channels, each with a dozen programme buttons.
  const [view, setView] = useState({ top: 0, height: 900 });
  useEffect(() => {
    const element = scroller.current;
    if (!element) return;
    let frame = 0;
    const measure = () => {
      frame = 0;
      setView((current) =>
        Math.abs(current.top - element.scrollTop) < GUIDE_ROW && current.height === element.clientHeight
          ? current
          : { top: element.scrollTop, height: element.clientHeight },
      );
    };
    const onScroll = () => {
      if (!frame) frame = requestAnimationFrame(measure);
    };
    measure();
    element.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onScroll);
    return () => {
      cancelAnimationFrame(frame);
      element.removeEventListener("scroll", onScroll);
      window.removeEventListener("resize", onScroll);
    };
  }, []);
  const firstRow = Math.max(0, Math.floor(view.top / GUIDE_ROW) - GUIDE_BUFFER);
  const lastRow = Math.min(channels.length, Math.ceil((view.top + view.height) / GUIDE_ROW) + GUIDE_BUFFER);

  const { data, error } = useCached(`livetv:guide:${start.getTime()}:${ids.length}`, async () => {
    const lists = await Promise.all(
      Array.from({ length: Math.ceil(ids.length / 100) }, (_, at) => client.livePrograms(ids.slice(at * 100, at * 100 + 100), start, end)),
    );
    const byChannel: Record<string, BaseItem[]> = {};
    for (const program of lists.flatMap((list) => list.Items ?? [])) {
      if (program.ChannelId) (byChannel[program.ChannelId] ??= []).push(program);
    }
    return byChannel;
  }, { maxAge: 5 * 60_000 });

  const slots = Array.from({ length: GUIDE_HOURS * 2 }, (_, at) => new Date(start.getTime() + at * 30 * 60_000));
  const width = GUIDE_HOURS * 60 * PX_PER_MINUTE;
  const nowLeft = ((now - start.getTime()) / 60_000) * PX_PER_MINUTE;
  const place = (program: BaseItem) => {
    const from = Math.max(Date.parse(program.StartDate ?? ""), start.getTime());
    const to = Math.min(Date.parse(program.EndDate ?? ""), end.getTime());
    return { left: ((from - start.getTime()) / 60_000) * PX_PER_MINUTE, width: Math.max(0, ((to - from) / 60_000) * PX_PER_MINUTE - 4) };
  };

  return (
    <div className="guide-wrap with-preview">
      <div className="guide-nav">
        <button className="btn-ghost" disabled={offsetHours <= 0} onClick={() => setOffsetHours((value) => Math.max(0, value - 3))}>
          ‹ Earlier
        </button>
        <span>{start.toLocaleDateString(undefined, { weekday: "long", month: "short", day: "numeric" })}</span>
        <button className="btn-ghost" disabled={offsetHours >= 7 * 24} onClick={() => setOffsetHours((value) => value + 3)}>
          Later ›
        </button>
        {canPreview ? (
          <button
            className="btn-ghost guide-preview-toggle"
            aria-pressed={previewOn}
            onClick={() => {
              const next = !previewOn;
              setPreviewOn(next);
              try {
                localStorage.setItem("finplay.guidePreview", next ? "on" : "off");
              } catch {
                // Private windows can refuse storage; the choice just lasts until the page closes.
              }
            }}
          >
            Live preview: {previewOn ? "on" : "off"}
          </button>
        ) : null}
      </div>
      <GuidePreview aimed={aimed} programs={aimed ? data?.[aimed.channel.Id] : undefined} state={preview.state} video={preview.props} now={now} enabled={previewOn || !canPreview} />
      {error ? <p className="empty">{error}</p> : null}
      <div className="guide" ref={scroller}>
        <div className="guide-grid" style={{ width: width + 180 }}>
          <div className="guide-times">
            <span className="guide-corner" />
            {slots.map((slot) => (
              <span key={slot.getTime()} style={{ width: 30 * PX_PER_MINUTE }}>
                {slot.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })}
              </span>
            ))}
          </div>
          {firstRow > 0 ? <div style={{ height: firstRow * GUIDE_ROW }} /> : null}
          {channels.slice(firstRow, lastRow).map((channel) => {
            const logo = primaryUrl(session, channel);
            return (
              <div key={channel.Id} className="guide-row" onMouseEnter={() => aim(channel)}>
                <button className="guide-channel" disabled={busy} onClick={() => void watch(channel)} onFocus={() => aim(channel)} title={`Watch ${channel.Name}`}>
                  {logo ? <img src={logo} alt="" loading="lazy" /> : null}
                  <span>
                    <b>{channel.ChannelNumber}</b> {logo ? "" : channel.Name}
                  </span>
                </button>
                <div className="guide-programs" style={{ width }}>
                  {(data?.[channel.Id] ?? []).map((program) => {
                    const box = place(program);
                    if (box.width <= 0) return null;
                    const airing = Date.parse(program.StartDate ?? "") <= now && Date.parse(program.EndDate ?? "") > now;
                    return (
                      <button
                        key={program.Id}
                        className={`guide-program${airing ? " airing" : ""}`}
                        style={{ left: box.left, width: box.width }}
                        disabled={!airing || busy}
                        onClick={() => airing && void watch(channel)}
                        onMouseEnter={() => aim(channel, program)}
                        onFocus={() => aim(channel, program)}
                        title={[program.Name, program.EpisodeTitle, program.Overview].filter(Boolean).join("\n\n")}
                      >
                        <strong>{program.Name}</strong>
                        <small>
                          {clock(program.StartDate)} – {clock(program.EndDate)}
                          {program.EpisodeTitle ? ` · ${program.EpisodeTitle}` : ""}
                        </small>
                      </button>
                    );
                  })}
                  {!data ? <span className="guide-loading" /> : null}
                </div>
              </div>
            );
          })}
          {lastRow < channels.length ? <div style={{ height: (channels.length - lastRow) * GUIDE_ROW }} /> : null}
          {nowLeft > 0 && nowLeft < width ? <span className="guide-now" style={{ left: 180 + nowLeft }} /> : null}
        </div>
      </div>
    </div>
  );
}
