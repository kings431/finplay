import { useCallback, useEffect, useRef, useState } from "react";
import { useParams } from "react-router-dom";
import { useSession } from "../../session";
import type { BaseItem } from "../../types";
import { Empty, PosterCard, Spinner, useOpen, usePageFocus } from "../ui";

const PAGE = 60;

const SORTS = [
  { key: "added", label: "Recently added", sortBy: "DateCreated,SortName", order: "Descending" },
  { key: "name", label: "A–Z", sortBy: "SortName", order: "Ascending" },
  { key: "year", label: "Newest", sortBy: "PremiereDate,ProductionYear,SortName", order: "Descending" },
  { key: "rating", label: "Top rated", sortBy: "CommunityRating,SortName", order: "Descending" },
] as const;

const FILTERS = [
  { key: "all", label: "All", filters: "" },
  { key: "unwatched", label: "Unwatched", filters: "IsUnplayed" },
  { key: "favorites", label: "Favorites", filters: "IsFavorite" },
] as const;

export function Library() {
  const { id = "" } = useParams();
  const { client, views } = useSession();
  const open = useOpen();
  const view = views.find((entry) => entry.Id === id);
  const types = view?.CollectionType === "tvshows" ? "Series" : view?.CollectionType === "movies" ? "Movie" : "Movie,Series,Video";
  const [sort, setSort] = useState<(typeof SORTS)[number]["key"]>("added");
  const [filter, setFilter] = useState<(typeof FILTERS)[number]["key"]>("all");
  const [items, setItems] = useState<BaseItem[]>([]);
  const [total, setTotal] = useState<number | null>(null);
  const [error, setError] = useState("");
  const loading = useRef(false);
  const query = useRef(0);

  const load = useCallback(
    async (start: number) => {
      if (!client || loading.current) return;
      loading.current = true;
      const mine = query.current;
      const chosen = SORTS.find((entry) => entry.key === sort)!;
      try {
        const page = await client.items({
          parentId: id,
          includeItemTypes: types,
          sortBy: chosen.sortBy,
          sortOrder: chosen.order,
          startIndex: start,
          limit: PAGE,
          filters: FILTERS.find((entry) => entry.key === filter)!.filters || undefined,
          slim: true,
        });
        if (mine !== query.current) return;
        setItems((previous) => (start === 0 ? page.Items ?? [] : [...previous, ...(page.Items ?? [])]));
        setTotal(page.TotalRecordCount ?? 0);
      } catch (err) {
        if (mine === query.current) setError(err instanceof Error ? err.message : "This library could not load.");
      } finally {
        loading.current = false;
      }
    },
    [client, id, types, sort, filter],
  );

  useEffect(() => {
    query.current++;
    loading.current = false;
    setItems([]);
    setTotal(null);
    setError("");
    void load(0);
  }, [load]);

  usePageFocus(total !== null);

  // Near the end of what's loaded, fetch the next page.
  const nearEnd = (index: number) => {
    if (total !== null && items.length < total && index > items.length - 21) void load(items.length);
  };

  return (
    <div className="page">
      <header className="page-head">
        <h1>{view?.Name ?? "Library"}</h1>
        <div className="chips" data-row>
          {SORTS.map((entry) => (
            <button key={entry.key} className={`chip${sort === entry.key ? " on" : ""}`} onClick={() => setSort(entry.key)}>
              {entry.label}
            </button>
          ))}
          <span className="chip-gap" />
          {FILTERS.map((entry) => (
            <button key={entry.key} className={`chip${filter === entry.key ? " on" : ""}`} onClick={() => setFilter(entry.key)}>
              {entry.label}
            </button>
          ))}
        </div>
        {total !== null ? <p className="count">{total} titles</p> : null}
      </header>
      {error ? <Empty>{error}</Empty> : null}
      {total === null && !error ? <Spinner /> : null}
      {total === 0 ? <Empty>Nothing here yet.</Empty> : null}
      <div className="grid">
        {items.map((item, index) => (
          <PosterCard key={item.Id} item={item} autoFocus={index === 0} onSelect={() => open(item)} onFocus={() => nearEnd(index)} />
        ))}
      </div>
    </div>
  );
}
