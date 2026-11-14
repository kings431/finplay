/** The rows Home shows after the basics, shared by the desktop and TV apps:
 * Top 10, "Because you watched", picks, genres, new releases and more. */
import type { Jellyfin } from "./jellyfin";
import type { BaseItem, ItemList } from "./types";

export const BROWSE = "Movie,Series";
/** Rows never page, and counting matches can double a query's time on a big library. */
export const NO_COUNT = { EnableTotalRecordCount: "false" };
export const DECADES = [1970, 1980, 1990, 2000, 2010];
export const GENRE_ROWS = 6;
export type HomeRow = {
  key: string;
  title: string;
  subtitle?: string;
  kind?: "poster" | "rank";
  items: BaseItem[];
  min?: number;
};

export async function discoveryRows(client: Jellyfin): Promise<HomeRow[]> {
  const decade = DECADES[Math.floor(Math.random() * DECADES.length)];
  const today = new Date();
  const recentCutoff = new Date(today.getFullYear() - 2, today.getMonth(), today.getDate()).toISOString();
  const [history, unseen, fresh, binge, acclaimed, collections, favorites, era, genreList] = await Promise.all([
    items(client.items({ slim: true, includeItemTypes: "Movie,Episode", sortBy: "DatePlayed", sortOrder: "Descending", filters: "IsPlayed", limit: 40, extra: NO_COUNT })),
    items(client.items({ slim: true, includeItemTypes: "Movie", filters: "IsUnplayed", sortBy: "Random", limit: 24, extra: NO_COUNT })),
    items(client.items({ slim: true, includeItemTypes: BROWSE, sortBy: "PremiereDate", sortOrder: "Descending", limit: 24, extra: { MinPremiereDate: recentCutoff, MaxPremiereDate: today.toISOString(), ...NO_COUNT } })),
    items(client.items({ slim: true, includeItemTypes: "Series", filters: "IsUnplayed", sortBy: "Random", limit: 24, extra: { MinCommunityRating: "7.5", ...NO_COUNT } })),
    items(client.items({ slim: true, includeItemTypes: "Movie", sortBy: "Random", limit: 24, extra: { MinCriticRating: "85", ...NO_COUNT } })),
    items(client.items({ slim: true, includeItemTypes: "BoxSet", sortBy: "Random", limit: 24, extra: NO_COUNT })),
    items(client.items({ slim: true, includeItemTypes: BROWSE, filters: "IsFavorite", sortBy: "Random", limit: 24, extra: NO_COUNT })),
    items(client.items({ slim: true, includeItemTypes: BROWSE, sortBy: "Random", limit: 24, years: decadeYears(decade), extra: NO_COUNT })),
    items(client.genres(undefined, BROWSE)),
  ]);

  const seeds = dedupeBy(
    history.map((item) => (item.Type === "Episode" && item.SeriesId ? { id: item.SeriesId, name: item.SeriesName ?? item.Name } : { id: item.Id, name: item.Name })),
    (seed) => seed.id,
  ).slice(0, 3);

  const weight = new Map<string, number>();
  for (const item of [...history, ...favorites]) for (const genre of item.Genres ?? []) weight.set(genre, (weight.get(genre) ?? 0) + 1);
  const names = shuffle(genreList.map((genre) => genre.Name)).sort((a, b) => (weight.get(b) ?? 0) - (weight.get(a) ?? 0));
  const liked = names.filter((name) => weight.get(name)).slice(0, 3);
  const genres = [...liked, ...names.filter((name) => !liked.includes(name))].slice(0, GENRE_ROWS);

  const [similar, genreRows] = await Promise.all([
    Promise.all(seeds.map((seed) => items(client.similar(seed.id)).then((found) => found.filter((item) => !item.UserData?.Played)))),
    Promise.all(genres.map((name) => items(client.items({ slim: true, includeItemTypes: BROWSE, genres: name, sortBy: "Random", limit: 24, extra: NO_COUNT })))),
  ]);

  const genre = (index: number): HomeRow | undefined =>
    genres[index] ? { key: `genre-${genres[index]}`, title: genres[index], items: genreRows[index] ?? [] } : undefined;
  const because = (index: number, title: string): HomeRow | undefined =>
    seeds[index] ? { key: `similar-${seeds[index].id}`, title: `${title} ${seeds[index].name}`, items: similar[index] ?? [] } : undefined;

  const rows: (HomeRow | undefined)[] = [
    because(0, "Because you watched"),
    { key: "unseen", title: "Picked for you", subtitle: "Movies you haven't seen yet", items: unseen },
    genre(0),
    because(1, "Because you watched"),
    { key: "fresh", title: "New releases", subtitle: "Out in the last two years", items: fresh },
    genre(1),
    { key: "binge", title: "Binge-worthy shows", subtitle: "Highly rated series you haven't finished", items: binge },
    genre(2),
    because(2, "More like"),
    { key: "acclaimed", title: "Critically acclaimed", items: acclaimed },
    genre(3),
    { key: "era", title: decade >= 2000 ? `The ${decade}s` : `Back to the '${String(decade).slice(2)}s`, items: era },
    genre(4),
    { key: "collections", title: "Collections", items: collections, min: 3 },
    { key: "favorites", title: "Your favorites", items: favorites, min: 1 },
    genre(5),
  ];
  return rows.filter((row): row is HomeRow => Boolean(row && row.items.length >= (row.min ?? 5)));
}

/** Whole days since the epoch in local time, so the Top 10 turns over at midnight. */
export function dayNumber() {
  const now = new Date();
  return Math.floor((now.getTime() - now.getTimezoneOffset() * 60000) / 86400000);
}

type TopLens = { title: string; subtitle: string; query: { includeItemTypes: string; genres?: string; years?: string } };

/** Today's lens on the ranking: everything, then movies, shows, a genre and a decade in turn. */
function topLens(day: number, genreNames: string[], serverName: string): TopLens {
  const where = serverName ? `on ${serverName}` : "on your server";
  const kind = day % 5;
  if (kind === 1) return { title: `Top 10 Movies ${where}`, subtitle: "Highest rated you haven't seen", query: { includeItemTypes: "Movie" } };
  if (kind === 2) return { title: `Top 10 Shows ${where}`, subtitle: "Highest rated you haven't seen", query: { includeItemTypes: "Series" } };
  const cycle = Math.floor(day / 5);
  if (kind === 3 && genreNames.length) {
    const genre = genreNames[cycle % genreNames.length];
    return { title: `Top 10 ${genre} ${where}`, subtitle: "Highest rated you haven't seen", query: { includeItemTypes: BROWSE, genres: genre } };
  }
  if (kind === 4) {
    const decade = DECADES[cycle % DECADES.length];
    return { title: `Top 10 of the ${decade}s ${where}`, subtitle: "Highest rated you haven't seen", query: { includeItemTypes: BROWSE, years: decadeYears(decade) } };
  }
  return { title: `Top 10 ${where}`, subtitle: "Highest rated you haven't seen", query: { includeItemTypes: BROWSE } };
}

export async function topRow(client: Jellyfin): Promise<HomeRow> {
  const [serverName, genreList] = await Promise.all([
    client.serverName().catch(() => ""),
    items(client.genres(undefined, BROWSE)),
  ]);
  const genreNames = genreList.map((genre) => genre.Name).sort();
  const ranked = (query: TopLens["query"]) =>
    items(client.items({ slim: true, ...query, filters: "IsUnplayed", sortBy: "CommunityRating,SortName", sortOrder: "Descending", limit: 10, extra: { MinCommunityRating: "1", ...NO_COUNT } }));
  const lens = topLens(dayNumber(), genreNames, serverName);
  const top = await ranked(lens.query);
  // A narrow lens on a small library can come up short; fall back to the whole library.
  if (top.length < 5) {
    const all = topLens(0, genreNames, serverName);
    return { key: "top", title: all.title, subtitle: all.subtitle, kind: "rank", items: await ranked(all.query) };
  }
  return { key: "top", title: lens.title, subtitle: lens.subtitle, kind: "rank", items: top };
}

export function items(request: Promise<ItemList>) {
  return request.then((list) => dedupe(list.Items ?? [])).catch(() => [] as BaseItem[]);
}

function decadeYears(decade: number) {
  return Array.from({ length: 10 }, (_, index) => decade + index).join(",");
}

export function shuffle<T>(list: T[]) {
  const copy = [...list];
  for (let index = copy.length - 1; index > 0; index--) {
    const swap = Math.floor(Math.random() * (index + 1));
    [copy[index], copy[swap]] = [copy[swap], copy[index]];
  }
  return copy;
}

export function dedupe(items: BaseItem[]) {
  return dedupeBy(items, (item) => item.Id);
}

export function dedupeBy<T>(list: T[], key: (value: T) => string) {
  const seen = new Set<string>();
  return list.filter((value) => {
    const id = key(value);
    if (seen.has(id)) return false;
    seen.add(id);
    return true;
  });
}

