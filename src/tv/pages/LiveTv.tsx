import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { useSession } from "../../session";
import { usePlayback } from "../../playback";
import { useCached } from "../../cache";
import { imageUrl } from "../../media";
import { dayKey, isLive, isOver, nhlSchedule, watchOptions, type NhlGame } from "../../sports";
import type { BaseItem } from "../../types";
import { focusElement } from "../nav";
import { Empty, Img, Spinner, usePageFocus } from "../ui";
import { lastChannel, setLineup } from "../lineup";

type Tab = "all" | "sports" | "favorites" | "hockey";

const ROW_REM = 7.5;
/** Rows drawn above and below the focused one; the rest of a 500-channel lineup isn't in the page. */
const WINDOW = 14;

function useNow(ms: number) {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), ms);
    return () => window.clearInterval(timer);
  }, [ms]);
  return now;
}

const clock = (stamp?: string) => (stamp ? new Date(stamp).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }) : "");

export function LiveTv() {
  const { client } = useSession();
  const channels = useCached(client ? "tv:channels" : null, async () => (await client!.liveChannels()).Items ?? [], { maxAge: 60_000 });
  const [tab, setTab] = useState<Tab>(() => (sessionStorage.getItem("finplay.tv.liveTab") as Tab) || "all");
  useEffect(() => sessionStorage.setItem("finplay.tv.liveTab", tab), [tab]);
  const list = useMemo(() => {
    const all = channels.data ?? [];
    if (tab === "sports") return all.filter((channel) => channel.CurrentProgram?.IsSports);
    if (tab === "favorites") return all.filter((channel) => channel.UserData?.IsFavorite);
    return all;
  }, [channels.data, tab]);
  usePageFocus(Boolean(channels.data));

  return (
    <div className="page live">
      <header className="page-head">
        <h1>Live TV</h1>
        <div className="chips" data-row>
          {(
            [
              ["all", "All channels"],
              ["sports", "Sports on now"],
              ["hockey", "NHL games"],
              ["favorites", "Favorites"],
            ] as const
          ).map(([key, label]) => (
            <button key={key} className={`chip${tab === key ? " on" : ""}`} onClick={() => setTab(key)}>
              {label}
            </button>
          ))}
        </div>
      </header>
      {channels.error && !channels.data ? <Empty>{channels.error}</Empty> : null}
      {!channels.data && !channels.error ? <Spinner /> : null}
      {channels.data ? tab === "hockey" ? <Games channels={channels.data} /> : <Channels key={tab} channels={list} empty={tab === "favorites" ? "No favorite channels yet." : tab === "sports" ? "No sports on right now." : "No channels."} /> : null}
    </div>
  );
}

/** One row per channel, drawn only around the focused one so long lineups stay quick. */
function Channels({ channels, empty }: { channels: BaseItem[]; empty: string }) {
  const { client } = useSession();
  const { play, busy } = usePlayback();
  const now = useNow(30_000);
  const [chosen, setIndex] = useState(() => Math.max(0, channels.findIndex((channel) => channel.Id === lastChannel())));
  const index = Math.min(chosen, Math.max(0, channels.length - 1));
  const listRef = useRef<HTMLDivElement>(null);
  const wantFocus = useRef(false);

  useLayoutEffect(() => {
    if (!wantFocus.current) return;
    wantFocus.current = false;
    focusElement(listRef.current?.querySelector<HTMLElement>(`[data-index="${index}"]`));
  }, [index]);

  if (!channels.length) return <Empty>{empty}</Empty>;
  const from = Math.max(0, index - WINDOW);
  const to = Math.min(channels.length, index + WINDOW + 1);

  const go = (next: number) => {
    const clamped = Math.max(0, Math.min(channels.length - 1, next));
    if (clamped === index) return;
    wantFocus.current = true;
    setIndex(clamped);
  };

  const onKey = (event: React.KeyboardEvent) => {
    const step = { ArrowDown: 1, ArrowUp: -1, ChannelDown: 8, ChannelUp: -8, PageDown: 8, PageUp: -8 }[event.key];
    if (step === undefined) return;
    // Up from the first channel goes to the tabs.
    if (event.key === "ArrowUp" && index === 0) return;
    event.preventDefault();
    go(index + step);
  };

  const watch = (channel: BaseItem) => {
    setLineup(channels, channel.Id);
    void play(channel, { fromStart: true, returnTo: "/livetv" });
  };

  return (
    <div className="channel-list" ref={listRef} style={{ height: `${channels.length * ROW_REM}rem` }} onKeyDown={onKey}>
      {channels.slice(from, to).map((channel, offset) => {
        const at = from + offset;
        const program = channel.CurrentProgram;
        const start = program?.StartDate ? Date.parse(program.StartDate) : 0;
        const end = program?.EndDate ? Date.parse(program.EndDate) : 0;
        const progress = start && end > start ? Math.min(1, Math.max(0, (now - start) / (end - start))) : 0;
        const left = end > now ? Math.round((end - now) / 60_000) : 0;
        return (
          <button
            key={channel.Id}
            className="channel-row"
            data-index={at}
            data-key={channel.Id}
            data-autofocus={at === index || undefined}
            style={{ top: `${at * ROW_REM}rem` }}
            disabled={busy}
            onFocus={() => {
              if (at !== index) setIndex(at);
            }}
            onClick={() => watch(channel)}
          >
            <span className="channel-number">{channel.ChannelNumber}</span>
            <span className="channel-logo">
              {client ? <Img className="contain" src={imageUrl(client.auth, channel.Id, "Primary", channel.ImageTags?.Primary, 0, 200)} /> : null}
            </span>
            <span className="channel-text">
              <span className="channel-name">{channel.Name}</span>
              <span className="channel-program">
                {program?.IsLive || program?.IsSports ? <em className="live-dot">LIVE</em> : null}
                {program?.Name ?? "No guide information"}
              </span>
              {program ? (
                <span className="channel-time">
                  {clock(program.StartDate)} – {clock(program.EndDate)}
                  {left ? ` · ${left} min left` : ""}
                </span>
              ) : null}
            </span>
            {progress > 0 ? (
              <span className="channel-progress">
                <i style={{ width: `${progress * 100}%` }} />
              </span>
            ) : null}
          </button>
        );
      })}
    </div>
  );
}

/** Tonight's NHL games, each with the channels showing it. */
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
    <div className="games">
      {games.map((game) => (
        <GameRow key={game.id} game={game} channels={channels} disabled={busy} onWatch={watch} />
      ))}
    </div>
  );
}

function GameRow({ game, channels, disabled, onWatch }: { game: NhlGame; channels: BaseItem[]; disabled: boolean; onWatch: (channel: BaseItem, list: BaseItem[]) => void }) {
  const options = watchOptions(game, channels);
  const live = isLive(game);
  const over = isOver(game);
  const status = live ? "LIVE" : over ? "Final" : clock(game.startTimeUTC);
  const score = live || over ? `${game.awayTeam.score ?? 0} – ${game.homeTeam.score ?? 0}` : "@";
  return (
    <section className={`game${live ? " is-live" : ""}`} data-row>
      <div className="game-teams">
        <Team team={game.awayTeam} />
        <span className="game-score">{score}</span>
        <Team team={game.homeTeam} />
        <span className={`game-status${live ? " live-dot" : ""}`}>{status}</span>
      </div>
      <div className="game-channels" data-track>
        {options.length ? (
          options.slice(0, 6).map(({ channel, reason }) => (
            <button key={channel.Id} className={`chip${reason === "airing" ? " on" : ""}`} disabled={disabled} onClick={() => onWatch(channel, options.map((option) => option.channel))}>
              {channel.ChannelNumber ? `${channel.ChannelNumber} ` : ""}
              {channel.Name.replace(/^[A-Za-z]{2} ?[A-Za-z]{2}:\s*/, "")}
            </button>
          ))
        ) : (
          <span className="muted">Not on any of your channels</span>
        )}
      </div>
    </section>
  );
}

function Team({ team }: { team: NhlGame["homeTeam"] }) {
  return (
    <span className="team">
      {team.darkLogo || team.logo ? <img src={team.darkLogo ?? team.logo} alt="" /> : null}
      <span>{team.placeName.default}</span>
      <strong>{team.commonName.default}</strong>
    </span>
  );
}
