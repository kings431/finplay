import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { useSession } from "../../session";
import { usePlayback } from "../../playback";
import { useCached } from "../../cache";
import { imageUrl } from "../../media";
import { channelName, dayKey, isLive, isLiveProgram, isOver, isSportsProgram, nhlSchedule, watchOptions, type NhlGame } from "../../sports";
import type { BaseItem } from "../../types";
import { focusElement, focusRail } from "../nav";
import { Empty, Img, Spinner, usePageFocus } from "../ui";
import { lastChannel, setLineup } from "../lineup";

type Tab = "guide" | "sports" | "favorites" | "hockey";

const TABS: [Tab, string][] = [
  ["guide", "Guide"],
  ["sports", "Sports on now"],
  ["hockey", "NHL games"],
  ["favorites", "Favorites"],
];

const MINUTE = 60_000;
const HALF_HOUR = 30 * MINUTE;
/** Guide geometry, in rem: one channel row, the channel column, and time across. */
const ROW = 5.5;
const CHANNEL_COLUMN = 19;
const WINDOW_MINUTES = 150;
const REM_PER_MINUTE = 0.55;
/** Rows drawn above and below the focused one; the rest of a big lineup isn't in the page. */
const DRAWN_ABOVE = 8;
const DRAWN_BELOW = 14;
/** Programmes are fetched for this many channels at a time, as rows come near. */
const BLOCK = 40;
/** How far ahead the guide loads and can be moved. */
const AHEAD_HOURS = 8;

function useNow(ms: number) {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), ms);
    return () => window.clearInterval(timer);
  }, [ms]);
  return now;
}

const clock = (at: number | string | undefined) => (at ? new Date(at).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }) : "");
const startOf = (program: BaseItem) => Date.parse(program.StartDate ?? "") || 0;
const endOf = (program: BaseItem) => Date.parse(program.EndDate ?? "") || 0;

export function LiveTv() {
  const { client } = useSession();
  const channels = useCached(client ? "tv:channels" : null, async () => (await client!.liveChannels()).Items ?? [], { maxAge: 60_000 });
  const [tab, setTab] = useState<Tab>(() => {
    const saved = sessionStorage.getItem("finplay.tv.liveTab") as Tab | null;
    return saved && TABS.some(([key]) => key === saved) ? saved : "guide";
  });
  useEffect(() => sessionStorage.setItem("finplay.tv.liveTab", tab), [tab]);
  const list = useMemo(() => {
    const all = channels.data ?? [];
    if (tab === "sports") return all.filter((channel) => isSportsProgram(channel.CurrentProgram));
    if (tab === "favorites") return all.filter((channel) => channel.UserData?.IsFavorite);
    return all;
  }, [channels.data, tab]);
  usePageFocus(Boolean(channels.data));

  return (
    <div className="page live">
      <header className="page-head">
        <h1>Live TV</h1>
        <div className="chips" data-row>
          {TABS.map(([key, label]) => (
            <button key={key} className={`chip${tab === key ? " on" : ""}`} onClick={() => setTab(key)}>
              {label}
            </button>
          ))}
        </div>
      </header>
      {channels.error && !channels.data ? <Empty>{channels.error}</Empty> : null}
      {!channels.data && !channels.error ? <Spinner /> : null}
      {channels.data ? (
        tab === "hockey" ? (
          <Games channels={channels.data} />
        ) : list.length ? (
          <Guide key={tab} channels={list} />
        ) : (
          <Empty>{tab === "favorites" ? "No favorite channels yet." : tab === "sports" ? "No sports on right now." : "No channels."}</Empty>
        )
      ) : null}
    </div>
  );
}

/** Programmes by channel id, loaded a block of channels at a time as the guide nears them. */
function usePrograms(channels: BaseItem[], from: number, near: number) {
  const { client } = useSession();
  const store = useRef(new Map<string, BaseItem[]>());
  const asked = useRef(new Set<number>());
  const [, setVersion] = useState(0);
  const first = Math.max(0, Math.floor((near - DRAWN_ABOVE) / BLOCK));
  const last = Math.floor((near + DRAWN_BELOW) / BLOCK);
  useEffect(() => {
    if (!client) return;
    for (let block = first; block <= last; block++) {
      if (asked.current.has(block) || block * BLOCK >= channels.length) continue;
      asked.current.add(block);
      const ids = channels.slice(block * BLOCK, block * BLOCK + BLOCK).map((channel) => channel.Id);
      client
        .livePrograms(ids, new Date(from), new Date(from + AHEAD_HOURS * 3_600_000))
        .then((list) => {
          for (const id of ids) store.current.set(id, []);
          for (const program of list.Items ?? []) if (program.ChannelId) store.current.get(program.ChannelId)?.push(program);
          setVersion((value) => value + 1);
        })
        .catch(() => asked.current.delete(block));
    }
  }, [client, channels, from, first, last]);
  return store.current;
}

/**
 * The guide: channels down, time across, like the desktop app. Up and Down
 * change channel keeping the time; Left and Right step through a channel's
 * programmes, moving the time window when they run off its edge; OK watches
 * the channel. The panel above describes the programme in focus.
 */
function Guide({ channels }: { channels: BaseItem[] }) {
  const { client } = useSession();
  const { play, busy } = usePlayback();
  const now = useNow(30_000);
  // The guide starts at the current half hour and never goes before it.
  const floor = useMemo(() => Math.floor(Date.now() / HALF_HOUR) * HALF_HOUR, []);
  const [windowStart, setWindowStart] = useState(floor);
  const [index, setIndex] = useState(() => Math.max(0, channels.findIndex((channel) => channel.Id === lastChannel())));
  const [cursor, setCursor] = useState(() => Date.now());
  const programs = usePrograms(channels, floor, index);
  const grid = useRef<HTMLDivElement>(null);
  const wantFocus = useRef(false);
  /** Focus belongs in the grid: from when the guide opens until the remote leaves it. */
  const owns = useRef(true);
  useEffect(() => {
    const onFocus = (event: FocusEvent) => {
      owns.current = Boolean(grid.current?.contains(event.target as Node));
    };
    document.addEventListener("focusin", onFocus);
    return () => document.removeEventListener("focusin", onFocus);
  }, []);
  const windowEnd = windowStart + WINDOW_MINUTES * MINUTE;
  const at = Math.min(index, channels.length - 1);

  const rowPrograms = useCallback(
    (channel: BaseItem) => (programs.get(channel.Id) ?? []).filter((program) => endOf(program) > windowStart && startOf(program) < windowEnd).sort((a, b) => startOf(a) - startOf(b)),
    [programs, windowStart, windowEnd],
  );
  /** The programme on `channel` at `time`, or null when the guide has nothing then. */
  const programAt = (channel: BaseItem, time: number) => (programs.get(channel.Id) ?? []).find((program) => startOf(program) <= time && endOf(program) > time) ?? null;

  const focused = channels[at];
  const focusedProgram = focused ? programAt(focused, cursor) ?? (cursor <= now ? focused.CurrentProgram ?? null : null) : null;
  const cellKey = (channel: BaseItem, program: BaseItem | null) => `${channel.Id}:${program?.Id ?? "none"}`;

  useLayoutEffect(() => {
    // The focused cell can be replaced under the remote, as when "Loading guide…" gives way to the programmes.
    const lost = owns.current && (!document.activeElement || document.activeElement === document.body);
    if (!wantFocus.current && !lost) return;
    wantFocus.current = false;
    focusElement(grid.current?.querySelector<HTMLElement>(`[data-cell="${CSS.escape(cellKey(focused, programAt(focused, cursor)))}"]`) ?? grid.current?.querySelector<HTMLElement>(`[data-channel="${at}"]`));
  });

  const moveTo = (nextIndex: number, nextCursor: number) => {
    wantFocus.current = true;
    const time = Math.max(nextCursor, Math.min(now, nextCursor), floor);
    setIndex(Math.max(0, Math.min(channels.length - 1, nextIndex)));
    setCursor(time);
    // Keep the cursor inside the window, a half hour at a time.
    if (time >= windowStart + WINDOW_MINUTES * MINUTE - 10 * MINUTE) setWindowStart(Math.floor((time - 60 * MINUTE) / HALF_HOUR) * HALF_HOUR);
    else if (time < windowStart) setWindowStart(Math.max(floor, Math.floor(time / HALF_HOUR) * HALF_HOUR));
  };

  const onKey = (event: React.KeyboardEvent) => {
    const key = event.key;
    const channel = channels[at];
    if (!channel) return;
    if (key === "ArrowUp" || key === "ArrowDown" || key === "ChannelUp" || key === "ChannelDown" || key === "PageUp" || key === "PageDown") {
      const step = key === "ArrowUp" ? -1 : key === "ArrowDown" ? 1 : key === "ChannelUp" || key === "PageUp" ? -8 : 8;
      event.preventDefault();
      // Up from the first channel goes to the tab that's open.
      if (step < 0 && at === 0) {
        focusElement(document.querySelector<HTMLElement>(".page.live .chips .chip.on"));
        return;
      }
      moveTo(at + step, cursor);
    } else if (key === "ArrowRight" || key === "ArrowLeft") {
      const list = (programs.get(channel.Id) ?? []).slice().sort((a, b) => startOf(a) - startOf(b));
      const current = programAt(channel, cursor);
      if (key === "ArrowRight") {
        const next = list.find((program) => startOf(program) >= (current ? endOf(current) : cursor + 1));
        event.preventDefault();
        if (next) moveTo(at, startOf(next));
        else if (cursor + HALF_HOUR < floor + AHEAD_HOURS * 3_600_000) moveTo(at, cursor + HALF_HOUR);
      } else {
        const before = [...list].reverse().find((program) => endOf(program) <= (current ? startOf(current) : cursor) && endOf(program) > floor);
        event.preventDefault();
        // Nothing earlier: Left goes to the menu.
        if (!before && (!current || startOf(current) <= floor || cursor <= Math.max(floor, now))) {
          focusRail();
          return;
        }
        moveTo(at, before ? Math.max(startOf(before), now) : Math.max(floor, cursor - HALF_HOUR));
      }
    }
  };

  const watch = (channel: BaseItem) => {
    setLineup(channels, channel.Id);
    void play(channel, { fromStart: true, returnTo: "/livetv" });
  };

  const from = Math.max(0, at - DRAWN_ABOVE);
  const to = Math.min(channels.length, at + DRAWN_BELOW + 1);
  const left = (time: number) => ((Math.max(time, windowStart) - windowStart) / MINUTE) * REM_PER_MINUTE;
  const slots = Array.from({ length: WINDOW_MINUTES / 30 }, (_, slot) => windowStart + slot * HALF_HOUR);
  const nowLeft = now >= windowStart && now < windowEnd ? left(now) : null;

  return (
    <div className="guide-page">
      <GuideInfo channel={focused} program={focusedProgram} now={now} />
      <div className="guide" ref={grid} onKeyDown={onKey}>
        <div className="guide-times">
          <span className="guide-corner">{new Date(windowStart).toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" })}</span>
          <div className="guide-slots">
            {slots.map((slot) => (
              <span key={slot} style={{ left: `${left(slot)}rem` }}>
                {clock(slot)}
              </span>
            ))}
          </div>
        </div>
        <div className="guide-scroll" data-scroll data-snap="third">
        <div className="guide-body" style={{ height: `${channels.length * ROW}rem` }}>
          {nowLeft !== null ? <span className="guide-now" style={{ left: `${CHANNEL_COLUMN + nowLeft}rem` }} /> : null}
          {channels.slice(from, to).map((channel, offset) => {
            const row = from + offset;
            const list = rowPrograms(channel);
            const loaded = programs.has(channel.Id);
            const active = row === at;
            return (
              <div key={channel.Id} className={`guide-row${active ? " is-current" : ""}`} data-row style={{ top: `${row * ROW}rem` }}>
                <div className="guide-channel">
                  <span className="guide-number">{channel.ChannelNumber}</span>
                  <span className="guide-logo">{client ? <Img className="contain" src={imageUrl(client.auth, channel.Id, "Primary", channel.ImageTags?.Primary, 0, 160)} /> : null}</span>
                  <span className="guide-name">{channelName(channel.Name)}</span>
                </div>
                <div className="guide-programs">
                  {list.length ? (
                    list.map((program) => {
                      const start = startOf(program);
                      const end = endOf(program);
                      const airing = start <= now && end > now;
                      return (
                        <button
                          key={program.Id}
                          className={`guide-cell${airing ? " airing" : ""}${isSportsProgram(program) ? " sports" : ""}`}
                          data-cell={cellKey(channel, program)}
                          data-channel={row}
                          data-autofocus={(active && start <= cursor && end > cursor) || undefined}
                          style={{ left: `${left(start)}rem`, width: `${Math.max(1, left(Math.min(end, windowEnd)) - left(start) - 0.25)}rem` }}
                          disabled={busy}
                          onFocus={() => {
                            if (row !== at || cursor < start || cursor >= end) {
                              setIndex(row);
                              setCursor(Math.max(start, now));
                            }
                          }}
                          onClick={() => watch(channel)}
                        >
                          <strong>{program.Name}</strong>
                          <span>
                            {clock(start)} – {clock(end)}
                          </span>
                        </button>
                      );
                    })
                  ) : (
                    <button
                      className="guide-cell empty"
                      data-cell={cellKey(channel, null)}
                      data-channel={row}
                      data-autofocus={active || undefined}
                      style={{ left: 0, width: `${WINDOW_MINUTES * REM_PER_MINUTE - 0.25}rem` }}
                      disabled={busy}
                      onFocus={() => {
                        if (row !== at) setIndex(row);
                      }}
                      onClick={() => watch(channel)}
                    >
                      <strong>{loaded ? channel.CurrentProgram?.Name ?? channel.Name : "Loading guide…"}</strong>
                    </button>
                  )}
                </div>
              </div>
            );
          })}
        </div>
        </div>
      </div>
    </div>
  );
}

/** What the focused programme is, above the grid. */
function GuideInfo({ channel, program, now }: { channel?: BaseItem; program: BaseItem | null; now: number }) {
  const { client } = useSession();
  if (!channel) return <div className="guide-info" />;
  const start = program ? startOf(program) : 0;
  const end = program ? endOf(program) : 0;
  const airing = start <= now && end > now;
  const progress = airing && end > start ? (now - start) / (end - start) : 0;
  const art = program?.ImageTags?.Primary && client ? imageUrl(client.auth, program.Id, "Primary", program.ImageTags.Primary, 0, 420) : undefined;
  // Most guides have no programme pictures; the channel's logo fills the space instead.
  const mark = !art && client && channel.ImageTags?.Primary ? imageUrl(client.auth, channel.Id, "Primary", channel.ImageTags.Primary, 0, 200) : undefined;
  return (
    <div className="guide-info">
      <div className={`guide-info-art${mark ? " is-logo" : ""}`}>{art ? <Img src={art} /> : mark ? <Img className="contain" src={mark} /> : null}</div>
      <div className="guide-info-text">
        <p className="eyebrow">
          {[channel.ChannelNumber, channelName(channel.Name)].filter(Boolean).join(" · ")}
        </p>
        <h2>
          {airing && isLiveProgram(program) ? <em className="live-dot">LIVE</em> : null}
          {program?.Name ?? "No guide information"}
        </h2>
        {program ? (
          <p className="meta">
            {airing ? "On now" : new Date(start).toDateString() === new Date(now).toDateString() ? "Today" : new Date(start).toLocaleDateString(undefined, { weekday: "long" })} · {clock(start)} – {clock(end)}
            {airing ? ` · ${Math.max(1, Math.round((end - now) / MINUTE))} min left` : ""}
          </p>
        ) : null}
        {program?.Overview ? <p className="guide-overview">{program.Overview}</p> : null}
        {progress > 0 ? (
          <span className="guide-progress">
            <i style={{ width: `${progress * 100}%` }} />
          </span>
        ) : null}
      </div>
    </div>
  );
}

/** Today's NHL games, each with the channels showing it. */
function Games({ channels }: { channels: BaseItem[] }) {
  const { play, busy } = usePlayback();
  const today = dayKey(new Date());
  const schedule = useCached(`nhl:${today}`, () => nhlSchedule(today), { maxAge: 60_000 });
  const games = useMemo(() => {
    const start = new Date();
    start.setHours(0, 0, 0, 0);
    const end = start.getTime() + 86_400_000 + 4 * 3_600_000;
    return (schedule.data ?? [])
      .filter((game) => {
        const at = Date.parse(game.startTimeUTC);
        return at >= start.getTime() - 3_600_000 && at < end;
      })
      .sort((a, b) => Number(isLive(b)) - Number(isLive(a)) || Date.parse(a.startTimeUTC) - Date.parse(b.startTimeUTC));
  }, [schedule.data]);
  if (schedule.error && !schedule.data) return <Empty>{schedule.error}</Empty>;
  if (!schedule.data) return <Spinner />;
  if (!games.length) return <Empty>No NHL games today.</Empty>;
  const watch = (channel: BaseItem, list: BaseItem[]) => {
    setLineup(list, channel.Id);
    void play(channel, { fromStart: true, returnTo: "/livetv" });
  };
  return (
    <div className="games" data-scroll>
      <div className="games-list">
        {games.map((game) => (
          <GameRow key={game.id} game={game} channels={channels} disabled={busy} onWatch={watch} />
        ))}
      </div>
    </div>
  );
}

/** One game: the game itself is a stop for the remote (OK watches the best channel), then its channels to the right. */
function GameRow({ game, channels, disabled, onWatch }: { game: NhlGame; channels: BaseItem[]; disabled: boolean; onWatch: (channel: BaseItem, list: BaseItem[]) => void }) {
  const options = watchOptions(game, channels);
  const live = isLive(game);
  const over = isOver(game);
  const status = live ? "LIVE" : over ? "Final" : clock(game.startTimeUTC);
  const score = live || over ? `${game.awayTeam.score ?? 0} – ${game.homeTeam.score ?? 0}` : "@";
  const list = options.map((option) => option.channel);
  return (
    <section className={`game${live ? " is-live" : ""}`} data-row>
      <button className="game-main" data-key={`game-${game.id}`} disabled={disabled || !options.length} onClick={() => options[0] && onWatch(options[0].channel, list)}>
        <Team team={game.awayTeam} />
        <span className="game-score">{score}</span>
        <Team team={game.homeTeam} />
        <span className={`game-status${live ? " live-dot" : ""}`}>{status}</span>
      </button>
      <div className="game-channels">
        {options.length ? (
          options.slice(0, 4).map(({ channel, reason }) => (
            <button key={channel.Id} className={`chip${reason === "airing" ? " on" : ""}`} disabled={disabled} onClick={() => onWatch(channel, list)}>
              {channel.ChannelNumber ? `${channel.ChannelNumber} ` : ""}
              {channel.Name.replace(/^[A-Za-z]{2} ?[A-Za-z]{2}:\s*/, "")}
            </button>
          ))
        ) : (
          <span className="muted">Not on your channels</span>
        )}
      </div>
    </section>
  );
}

function Team({ team }: { team: NhlGame["homeTeam"] }) {
  return (
    <span className="team">
      {team.darkLogo || team.logo ? <img src={team.darkLogo ?? team.logo} alt="" /> : null}
      <strong>{team.commonName.default}</strong>
    </span>
  );
}
