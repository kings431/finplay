import type { Jellyfin } from "./jellyfin";
import type { BaseItem } from "./types";

const RECENT_KEY = "finplay.recentSearches";
export const RECENT_MAX = 8;
export const SUGGEST_MAX_AGE = 20 * 60 * 1000;
const SUGGEST_LIMIT = 18;

export function loadRecent(): string[] {
  try {
    const list: unknown = JSON.parse(localStorage.getItem(RECENT_KEY) ?? "[]");
    return Array.isArray(list) ? list.filter((value): value is string => typeof value === "string").slice(0, RECENT_MAX) : [];
  } catch {
    return [];
  }
}

export function storeRecent(list: string[]) {
  try {
    localStorage.setItem(RECENT_KEY, JSON.stringify(list));
  } catch {
    // Storage full or blocked: recent searches just aren't kept.
  }
}

/** `query` at the front of `list`, once. */
export function withRecent(list: string[], query: string) {
  return [query, ...list.filter((value) => value.toLowerCase() !== query.toLowerCase())].slice(0, RECENT_MAX);
}

/**
 * Random unwatched, well-rated titles. `/Items/Suggestions` picks much the same
 * but can't trim its fields, so it answers several times slower and larger.
 */
export async function suggestions(client: Jellyfin) {
  const pick = (includeItemTypes: string) =>
    client
      .items({ slim: true, includeItemTypes, filters: "IsUnplayed", sortBy: "Random", limit: SUGGEST_LIMIT, extra: { MinCommunityRating: "6.5", EnableTotalRecordCount: "false" } })
      .then((list) => list.Items ?? [])
      .catch(() => [] as BaseItem[]);
  const [movies, shows] = await Promise.all([pick("Movie"), pick("Series")]);
  return { movies, shows };
}
