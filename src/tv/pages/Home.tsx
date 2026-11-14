import { useEffect, useMemo, useRef, useState } from "react";
import { useSession } from "../../session";
import { useCached } from "../../cache";
import type { BaseItem } from "../../types";
import { backdrop, ChannelCard, Img, logo, metaLine, PosterCard, Row, Spinner, useOpen, usePageFocus, WideCard } from "../ui";

/** How long focus rests on a card before the backdrop follows it; skimming a row loads nothing. */
const SETTLE_MS = 350;

export function Home() {
  const { client, views, userId } = useSession();
  const open = useOpen();
  const resume = useCached(client ? `tv:resume:${userId}` : null, async () => (await client!.resume()).Items ?? [], { persist: true });
  const nextUp = useCached(client ? `tv:nextup:${userId}` : null, async () => (await client!.nextUp()).Items ?? [], { persist: true });
  const media = useMemo(() => views.filter((view) => view.CollectionType === "movies" || view.CollectionType === "tvshows"), [views]);
  const hasLive = views.some((view) => view.CollectionType === "livetv");
  const latest = useCached(
    client && media.length ? `tv:latest:${userId}:${media.map((view) => view.Id).join(",")}` : null,
    async () => Promise.all(media.map(async (view) => ({ view, items: await client!.latest(view.Id).catch(() => [] as BaseItem[]) }))),
    { persist: true },
  );
  const live = useCached(
    client && hasLive ? "tv:onnow" : null,
    async () => {
      const channels = (await client!.liveChannels()).Items ?? [];
      // Sports first, then whatever else is live; a row, not the whole guide.
      const score = (channel: BaseItem) => (channel.CurrentProgram?.IsSports ? 0 : channel.CurrentProgram?.IsLive ? 1 : 2);
      return channels
        .filter((channel) => channel.CurrentProgram)
        .sort((a, b) => score(a) - score(b))
        .slice(0, 20);
    },
    { maxAge: 60_000 },
  );

  const continuing = useMemo(() => {
    const seen = new Set<string>();
    const list: BaseItem[] = [];
    for (const item of [...(resume.data ?? []), ...(nextUp.data ?? [])]) {
      const key = item.SeriesId ?? item.Id;
      if (seen.has(key)) continue;
      seen.add(key);
      list.push(item);
    }
    return list;
  }, [resume.data, nextUp.data]);

  const featuredDefault = continuing[0] ?? latest.data?.find((group) => group.items.length)?.items[0];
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
  return (
    <div className="home">
      <Hero item={shown} />
      <div className="home-rows" data-scroll>
        {continuing.length ? (
          <Row title="Continue watching" top>
            {continuing.map((item, index) => (
              <WideCard key={item.Id} item={item} autoFocus={index === 0} onSelect={() => open(item, "play")} onFocus={() => feature(item)} />
            ))}
          </Row>
        ) : null}
        {live.data?.length ? (
          <Row title="On now">
            {live.data.map((channel) => (
              <ChannelCard key={channel.Id} item={channel} onSelect={() => open(channel)} onFocus={() => feature(channel.CurrentProgram ?? channel)} />
            ))}
          </Row>
        ) : null}
        {(latest.data ?? []).map(({ view, items }) =>
          items.length ? (
            <Row key={view.Id} title={`Latest ${view.Name}`}>
              {items.map((item) => (
                <PosterCard key={item.Id} item={item} onSelect={() => open(item)} onFocus={() => feature(item)} />
              ))}
            </Row>
          ) : null,
        )}
      </div>
    </div>
  );
}

/** The top of Home: whatever the remote rests on, large. */
function Hero({ item }: { item?: BaseItem }) {
  const { client } = useSession();
  if (!client || !item) return <div className="hero hero-empty" />;
  const art = backdrop(client.auth, item);
  const mark = logo(client.auth, item);
  const title = item.Type === "Episode" ? item.SeriesName : item.Name;
  return (
    <div className="hero">
      <div className="hero-art" key={art ?? item.Id}>
        <Img src={art} />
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
