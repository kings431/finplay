import { useEffect, useMemo, useState } from "react";
import { useNavigate, useParams } from "react-router-dom";
import { useSession } from "../../session";
import { usePlayback } from "../../playback";
import { invalidate, useCached } from "../../cache";
import { episodeCode, formatClock, streamBadge, ticksToSeconds } from "../../media";
import type { BaseItem } from "../../types";
import { backdrop, Empty, Img, logo, metaLine, PosterCard, progressOf, Row, Spinner, still, usePageFocus } from "../ui";

export function Detail() {
  const { id = "" } = useParams();
  const { client } = useSession();
  const loaded = useCached(client ? `tv:item:${id}` : null, () => client!.item(id));
  const item = loaded.data;
  usePageFocus(Boolean(item));
  if (loaded.error && !item) return <Empty>{loaded.error}</Empty>;
  if (!item || !client) return <Spinner />;
  return <ItemPage key={item.Id} item={item} />;
}

function ItemPage({ item }: { item: BaseItem }) {
  const { client } = useSession();
  const { play, busy } = usePlayback();
  const navigate = useNavigate();
  const [favorite, setFavorite] = useState(Boolean(item.UserData?.IsFavorite));
  const [watched, setWatched] = useState(Boolean(item.UserData?.Played));
  const series = item.Type === "Series";
  const nextUp = useCached(client && series ? `tv:nextup:${item.Id}` : null, async () => (await client!.nextUp(item.Id)).Items?.[0] ?? null);
  const similar = useCached(client ? `tv:similar:${item.Id}` : null, async () => (await client!.similar(item.Id, 16)).Items ?? []);
  const auth = client!.auth;
  const art = backdrop(auth, item);
  const mark = logo(auth, item);
  const resumeAt = ticksToSeconds(item.UserData?.PlaybackPositionTicks);
  const target = series ? nextUp.data ?? undefined : item;
  const source = item.MediaSources?.[0];
  const badge = source ? streamBadge(source) : "";

  const toggleFavorite = async () => {
    const next = !favorite;
    setFavorite(next);
    await client!.setFavorite(item.Id, next).catch(() => setFavorite(!next));
    invalidate("tv:");
  };
  const toggleWatched = async () => {
    const next = !watched;
    setWatched(next);
    await client!.setPlayed(item.Id, next).catch(() => setWatched(!next));
    invalidate("tv:");
  };

  return (
    <div className="detail">
      <div className="detail-art">
        <Img src={art} />
      </div>
      <div className="detail-shade" />
      <div className="detail-body">
        <div className="detail-copy" data-row data-top>
          {item.Type === "Episode" && item.SeriesName ? <p className="eyebrow">{item.SeriesName}</p> : null}
          {mark && item.Type !== "Episode" ? <img className="detail-logo" src={mark} alt={item.Name} /> : <h1 className="detail-title">{item.Name}</h1>}
          <p className="meta">
            {metaLine(item).join("  ·  ")}
            {badge ? <span className="badge">{badge}</span> : null}
          </p>
          {item.Genres?.length ? <p className="genres">{item.Genres.slice(0, 4).join(" · ")}</p> : null}
          {item.Overview ? <p className="overview">{item.Overview}</p> : null}
          <div className="actions">
            {item.Type === "TvChannel" ? (
              <button className="btn btn-primary" data-autofocus disabled={busy} onClick={() => void play(item, { fromStart: true, returnTo: "/livetv" })}>
                ▶ Watch live
              </button>
            ) : series ? (
              target ? (
                <button className="btn btn-primary" data-autofocus disabled={busy} onClick={() => void play(target, { resume: true })}>
                  ▶ {progressOf(target) > 0 ? "Resume" : "Play"} {episodeCode(target)}
                </button>
              ) : null
            ) : resumeAt > 30 ? (
              <>
                <button className="btn btn-primary" data-autofocus disabled={busy} onClick={() => void play(item, { startAt: resumeAt })}>
                  ▶ Resume from {formatClock(resumeAt)}
                </button>
                <button className="btn" disabled={busy} onClick={() => void play(item, { fromStart: true, startAt: 0 })}>
                  ↺ From the start
                </button>
              </>
            ) : (
              <button className="btn btn-primary" data-autofocus disabled={busy} onClick={() => void play(item, { fromStart: true, startAt: 0 })}>
                ▶ Play
              </button>
            )}
            {item.Type !== "TvChannel" ? (
              <>
                <button className={`btn${favorite ? " on" : ""}`} onClick={() => void toggleFavorite()}>
                  {favorite ? "♥ Favorite" : "♡ Favorite"}
                </button>
                <button className={`btn${watched ? " on" : ""}`} onClick={() => void toggleWatched()}>
                  {watched ? "✓ Watched" : "Mark watched"}
                </button>
              </>
            ) : null}
            {item.Type === "Episode" && item.SeriesId ? (
              <button className="btn" onClick={() => navigate(`/item/${item.SeriesId}`)}>
                Go to series
              </button>
            ) : null}
          </div>
        </div>
        {series ? <Seasons series={item} /> : null}
        {item.People?.length ? <Cast item={item} /> : null}
        {similar.data?.length ? (
          <Row title="More like this">
            {similar.data.map((entry) => (
              <PosterCard key={entry.Id} item={entry} onSelect={() => navigate(`/item/${entry.Id}`)} />
            ))}
          </Row>
        ) : null}
      </div>
    </div>
  );
}

function Seasons({ series }: { series: BaseItem }) {
  const { client } = useSession();
  const { play, busy } = usePlayback();
  const seasons = useCached(client ? `tv:seasons:${series.Id}` : null, async () => (await client!.seasons(series.Id)).Items ?? []);
  const [chosen, setChosen] = useState<string | null>(null);
  // Open on the first season with something unwatched.
  const initial = useMemo(() => seasons.data?.find((season) => (season.UserData?.UnplayedItemCount ?? 0) > 0) ?? seasons.data?.[0], [seasons.data]);
  const seasonId = chosen ?? initial?.Id ?? null;
  const episodes = useCached(client && seasonId ? `tv:episodes:${seasonId}` : null, async () => (await client!.episodes(series.Id, seasonId!)).Items ?? []);
  useEffect(() => setChosen(null), [series.Id]);
  if (!seasons.data?.length) return null;
  return (
    <>
      {seasons.data.length > 1 ? (
        <div className="chips seasons" data-row>
          {seasons.data.map((season) => (
            <button key={season.Id} className={`chip${season.Id === seasonId ? " on" : ""}`} onFocus={() => setChosen(season.Id)} onClick={() => setChosen(season.Id)}>
              {season.Name}
            </button>
          ))}
        </div>
      ) : null}
      <section className="row" data-row>
        <h2 className="row-title">{seasons.data.find((season) => season.Id === seasonId)?.Name ?? "Episodes"}</h2>
        <div className="row-track">
          <div className="row-strip" data-track>
            {(episodes.data ?? []).map((episode) => (
              <EpisodeCard key={episode.Id} episode={episode} disabled={busy} onSelect={() => void play(episode, { resume: true })} />
            ))}
          </div>
        </div>
      </section>
    </>
  );
}

function EpisodeCard({ episode, onSelect, disabled }: { episode: BaseItem; onSelect: () => void; disabled: boolean }) {
  const { client } = useSession();
  const progress = progressOf(episode);
  return (
    <button className="card episode-card" data-key={episode.Id} onClick={onSelect} disabled={disabled}>
      <div className="card-art wide-art">
        <span className="card-fallback">{episode.Name}</span>
        {client ? <Img src={still(client.auth, episode)} /> : null}
        {episode.UserData?.Played ? <span className="card-check">✓</span> : null}
        {progress > 0 ? <span className="card-progress"><i style={{ width: `${progress * 100}%` }} /></span> : null}
      </div>
      <span className="card-title">
        {episode.IndexNumber ? `${episode.IndexNumber}. ` : ""}
        {episode.Name}
      </span>
      {episode.Overview ? <span className="card-overview">{episode.Overview}</span> : null}
    </button>
  );
}

function Cast({ item }: { item: BaseItem }) {
  const people = (item.People ?? []).filter((person) => person.Type === "Actor").slice(0, 16);
  if (!people.length) return null;
  return (
    <section className="row cast" data-row>
      <h2 className="row-title">Cast</h2>
      <div className="row-track">
        <div className="row-strip">
        {people.map((person) => (
          <div key={`${person.Id}-${person.Role}`} className="person">
            <strong>{person.Name}</strong>
            {person.Role ? <span>{person.Role}</span> : null}
          </div>
        ))}
        </div>
      </div>
    </section>
  );
}
