import { useEffect, useMemo, useRef, useState } from "react";
import { useSession } from "../../session";
import { useCached } from "../../cache";
import type { BaseItem } from "../../types";
import { dayNumber, discoveryRows, topRow } from "../../homeRows";
import { channelName, isLiveProgram, isPlaceholder, isSportsProgram, programTitle } from "../../sports";
import { TrailerPreview } from "../trailer";
import { backdrop, ChannelCard, ChannelMark, Img, logo, metaLine, PosterCard, Row, Spinner, useOpen, usePageFocus, WideCard } from "../ui";

/** How long focus rests on a card before the backdrop follows it; skimming a row loads nothing. */
const SETTLE_MS = 350;
/** Rows drawn at first, and how many more join as focus nears the last one; a TV builds a long page slowly. */
const FIRST_ROWS = 6;
const MORE_ROWS = 4;

export function Home() {
  const { client, views, userId } = useSession();
  const open = useOpen();
  const resume = useCached(client ? `tv:resume:${userId}` : null, async () => (await client!.resume()).Items ?? [], { persist: true });
  const nextUp = useCached(client ? `tv:nextup:${userId}` : null, async () => (await client!.nextUp()).Items ?? [], { persist: true });
  const media = useMemo(() => views.filter((view) => view.CollectionType === "movies" || view.CollectionType === "tvshows"), [views]);
  const hasLive = views.some((view) => view.CollectionType === "livetv");
  const latest = useCached(
    client && media.length ? `tv:latest-shows:${userId}:${media.map((view) => view.Id).join(",")}` : null,
    // A shows library answers with new episodes and seasons; the row shows their shows, once each.
    async () =>
      Promise.all(
        media.map(async (view) => {
          const items = await client!.latest(view.Id).catch(() => [] as BaseItem[]);
          return { view, items: view.CollectionType === "tvshows" ? asShows(items) : items };
        }),
      ),
    { persist: true },
  );
  const live = useCached(
    client && hasLive ? "tv:onnow" : null,
    async () => {
      const channels = (await client!.liveChannels()).Items ?? [];
      // Sports first, then whatever else is live; a row, not the whole guide.
      const score = (channel: BaseItem) => (isSportsProgram(channel.CurrentProgram) ? 0 : isLiveProgram(channel.CurrentProgram) ? 1 : 2);
      return channels
        .filter((channel) => channel.CurrentProgram && !isPlaceholder(channel.CurrentProgram))
        .sort((a, b) => score(a) - score(b))
        .slice(0, 20);
    },
    { maxAge: 60_000 },
  );

  // The same rows as the desktop Home after the basics.
  const top = useCached(client ? `home-top:${userId}:${dayNumber()}` : null, () => topRow(client!), { maxAge: 30 * 60_000, persist: true });
  const more = useCached(client ? `home-more:${userId}` : null, () => discoveryRows(client!), { maxAge: 20 * 60_000, persist: true });
  const [drawn, setDrawn] = useState(FIRST_ROWS);

  const continuing = resume.data ?? [];
  // Next up without what's already in Continue watching.
  const upNext = useMemo(() => {
    const started = new Set(continuing.map((item) => item.SeriesId ?? item.Id));
    return (nextUp.data ?? []).filter((item) => !started.has(item.SeriesId ?? item.Id));
  }, [continuing, nextUp.data]);

  const featuredDefault = continuing[0] ?? upNext[0] ?? latest.data?.find((group) => group.items.length)?.items[0];
  const [featured, setFeatured] = useState<BaseItem | undefined>();
  const settle = useRef(0);
  const feature = (item: BaseItem) => {
    window.clearTimeout(settle.current);
    settle.current = window.setTimeout(() => setFeatured(item), SETTLE_MS);
  };
  useEffect(() => () => window.clearTimeout(settle.current), []);
  const shown = featured ?? featuredDefault;

  const ready = !resume.loading || continuing.length > 0 || Boolean(latest.data);
  usePageFocus(ready);

  if (!ready) return <Spinner />;
  const card = (item: BaseItem) => <PosterCard key={item.Id} item={item} onSelect={() => open(item)} onFocus={() => feature(item)} />;
  const discovery = (more.data ?? []).filter((row) => row.key !== "top");
  const rows = [
    continuing.length ? (
      <Row key="resume" title="Continue watching" top>
        {continuing.map((item, index) => (
          <WideCard key={item.Id} item={item} autoFocus={index === 0} onSelect={() => open(item, "play")} onFocus={() => feature(item)} />
        ))}
      </Row>
    ) : null,
    upNext.length ? (
      <Row key="next" title="Next up" top={!continuing.length}>
        {upNext.map((item) => (
          <WideCard key={item.Id} item={item} onSelect={() => open(item, "play")} onFocus={() => feature(item)} />
        ))}
      </Row>
    ) : null,
    top.data && top.data.items.length >= 5 ? (
      <Row key="top" title={top.data.title}>
        {top.data.items.map((item, rank) => (
          <div key={item.Id} className="rank">
            <span className="rank-number">{rank + 1}</span>
            {card(item)}
          </div>
        ))}
      </Row>
    ) : null,
    live.data?.length ? (
      <Row key="live" title="On now">
        {live.data.map((channel) => (
          <ChannelCard key={channel.Id} item={channel} onSelect={() => open(channel)} onFocus={() => feature(channel)} />
        ))}
      </Row>
    ) : null,
    ...(latest.data ?? []).map(({ view, items }) =>
      items.length ? (
        <Row key={view.Id} title={`Recently added ${view.CollectionType === "tvshows" ? "shows" : view.CollectionType === "movies" ? "movies" : view.Name}`}>
          {items.map(card)}
        </Row>
      ) : null,
    ),
    ...discovery.map((row) => (
      <Row key={row.key} title={row.title}>
        {row.items.map(card)}
      </Row>
    )),
  ].filter(Boolean);

  return (
    <div className="home">
      <Hero item={shown} />
      <div
        className="home-rows"
        data-scroll
        data-snap="top"
        onFocus={(event) => {
          // Two rows from the end of what's drawn, draw more.
          const sections = [...event.currentTarget.querySelectorAll(".home-rows-content > .row")];
          const at = sections.findIndex((section) => section.contains(event.target as Node));
          if (at >= drawn - 2 && drawn < rows.length) setDrawn((count) => count + MORE_ROWS);
        }}
      >
        <div className="home-rows-content">{rows.slice(0, drawn)}</div>
      </div>
    </div>
  );
}

/** Episodes and seasons as the shows they belong to, each show once, newest first. */
function asShows(items: BaseItem[]): BaseItem[] {
  const seen = new Set<string>();
  const shows: BaseItem[] = [];
  for (const item of items) {
    if (item.Type === "Series") {
      if (!seen.has(item.Id)) shows.push(item);
      seen.add(item.Id);
      continue;
    }
    if (!item.SeriesId || seen.has(item.SeriesId)) continue;
    seen.add(item.SeriesId);
    shows.push({
      Id: item.SeriesId,
      Name: item.SeriesName ?? item.Name,
      Type: "Series",
      ImageTags: item.SeriesPrimaryImageTag ? { Primary: item.SeriesPrimaryImageTag } : {},
      ParentBackdropItemId: item.ParentBackdropItemId,
      ParentBackdropImageTags: item.ParentBackdropImageTags,
      ProductionYear: item.ProductionYear,
    } as BaseItem);
  }
  return shows;
}

/** The top of Home: whatever the remote rests on, large. */
function Hero({ item }: { item?: BaseItem }) {
  const { client } = useSession();
  if (!client || !item) return <div className="hero hero-empty" />;
  if (item.Type === "TvChannel") return <ChannelHero channel={item} />;
  const art = backdrop(client.auth, item);
  const mark = logo(client.auth, item);
  const title = item.Type === "Episode" ? item.SeriesName : item.Name;
  return (
    <div className="hero">
      <div className="hero-art" key={art ?? item.Id}>
        <Img src={art} />
        <TrailerPreview item={item} />
      </div>
      <div className="hero-shade" />
      <div className="hero-copy">
        {mark ? <img className="hero-logo" src={mark} alt={title ?? ""} /> : <h1 className="hero-title">{title}</h1>}
        {item.Type === "Episode" ? <p className="hero-episode">{item.Name}</p> : null}
        <p className="meta">{metaLine(item).join("  ·  ")}</p>
        {item.Overview ? <p className="hero-overview">{item.Overview}</p> : null}
      </div>
    </div>
  );
}

/** The hero for a channel: what's on, where, and until when. */
function ChannelHero({ channel }: { channel: BaseItem }) {
  const { client } = useSession();
  const program = channel.CurrentProgram;
  const start = program?.StartDate ? new Date(program.StartDate) : null;
  const end = program?.EndDate ? new Date(program.EndDate) : null;
  const clock = (date: Date) => date.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  const minutesLeft = end ? Math.max(0, Math.round((end.getTime() - Date.now()) / 60_000)) : 0;
  const left = minutesLeft >= 60 ? `${Math.floor(minutesLeft / 60)}h ${minutesLeft % 60}m left` : minutesLeft > 0 ? `${minutesLeft}m left` : "";
  const art = program && client ? backdrop(client.auth, program) : undefined;
  return (
    <div className="hero hero-channel">
      {art ? (
        <div className="hero-art" key={art}>
          <Img src={art} />
        </div>
      ) : null}
      <div className="hero-shade" />
      <div className="hero-copy">
        <div className="hero-channel-line">
          <ChannelMark item={channel} auth={client?.auth} className="small" />
          <span>{[channel.ChannelNumber, channelName(channel.Name)].filter(Boolean).join("  ")}</span>
        </div>
        <h1 className="hero-title">{programTitle(program) || channelName(channel.Name)}</h1>
        <p className="meta">
          {isLiveProgram(program) ? <em className="live-dot">LIVE</em> : null}
          {[start && end ? `${clock(start)} – ${clock(end)}` : "", left].filter(Boolean).join("  ·  ")}
        </p>
        {program?.Overview ? <p className="hero-overview">{program.Overview}</p> : null}
      </div>
    </div>
  );
}
