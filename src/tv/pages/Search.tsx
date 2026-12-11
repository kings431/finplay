import { useEffect, useState } from "react";
import { useSession } from "../../session";
import { useCached } from "../../cache";
import { loadRecent, storeRecent, suggestions, SUGGEST_MAX_AGE, withRecent } from "../../searchSuggest";
import type { BaseItem } from "../../types";
import { Empty, PosterCard, Row, Spinner, useOpen, usePageFocus, WideCard } from "../ui";

let lastTerm = "";

export function Search() {
  const { client, userId } = useSession();
  const open = useOpen();
  const [term, setTerm] = useState(lastTerm);
  const [results, setResults] = useState<{ term: string; titles: BaseItem[]; episodes: BaseItem[] } | null>(null);
  const [busy, setBusy] = useState(false);
  const [recent, setRecent] = useState(loadRecent);
  const suggested = useCached(client ? `search-suggest:${userId}` : null, () => suggestions(client!), { maxAge: SUGGEST_MAX_AGE, persist: true });
  usePageFocus(true);

  useEffect(() => {
    lastTerm = term;
    const query = term.trim();
    if (!client || query.length < 2) {
      setResults(null);
      return;
    }
    let cancel = false;
    const timer = window.setTimeout(async () => {
      setBusy(true);
      try {
        const [titles, episodes] = await Promise.all([client.search(query, "Movie,Series,BoxSet", 30), client.search(query, "Episode", 20)]);
        if (!cancel) setResults({ term: query, titles: titles.Items ?? [], episodes: episodes.Items ?? [] });
      } catch {
        if (!cancel) setResults({ term: query, titles: [], episodes: [] });
      } finally {
        if (!cancel) setBusy(false);
      }
    }, 450);
    return () => {
      cancel = true;
      window.clearTimeout(timer);
    };
  }, [client, term]);

  const saveRecent = (next: string[]) => {
    setRecent(next);
    storeRecent(next);
  };
  // A search counts once something from it is opened.
  const openResult = (item: BaseItem) => {
    if (results) saveRecent(withRecent(recent, results.term));
    open(item);
  };
  const idle = term.trim().length < 2;

  return (
    <div className="page search">
      <header className="page-head">
        <h1>Search</h1>
        <input
          className="search-input"
          data-autofocus
          type="search"
          value={term}
          placeholder="Movies, shows, episodes"
          autoComplete="off"
          onChange={(event) => setTerm(event.target.value)}
          onKeyDown={(event) => {
            // The TV keyboard's Done.
            if (event.key === "Enter" || event.key === "Accept") (event.target as HTMLInputElement).blur();
          }}
        />
      </header>
      <>
          {idle ? (
            <>
              {recent.length ? (
                <section className="search-recent" data-row>
                  <h2 className="row-title">Recent searches</h2>
                  <div className="chips">
                    {recent.map((value) => (
                      <button key={value} className="chip" onClick={() => setTerm(value)}>
                        {value}
                      </button>
                    ))}
                    <button className="chip chip-quiet" onClick={() => saveRecent([])}>
                      Clear
                    </button>
                  </div>
                </section>
              ) : null}
              {suggested.data?.movies.length ? (
                <Row title="Suggested movies">
                  {suggested.data.movies.map((item) => (
                    <PosterCard key={item.Id} item={item} onSelect={() => open(item)} />
                  ))}
                </Row>
              ) : null}
              {suggested.data?.shows.length ? (
                <Row title="Suggested shows">
                  {suggested.data.shows.map((item) => (
                    <PosterCard key={item.Id} item={item} onSelect={() => open(item)} />
                  ))}
                </Row>
              ) : null}
              {!suggested.data && suggested.loading ? <Spinner /> : null}
            </>
          ) : null}
          {busy && !results ? <Spinner /> : null}
          {results && !results.titles.length && !results.episodes.length ? <Empty>Nothing found for “{results.term}”.</Empty> : null}
          {!idle && results?.titles.length ? (
            <Row title="Movies and shows">
              {results.titles.map((item) => (
                <PosterCard key={item.Id} item={item} onSelect={() => openResult(item)} />
              ))}
            </Row>
          ) : null}
          {!idle && results?.episodes.length ? (
            <Row title="Episodes">
              {results.episodes.map((item) => (
                <WideCard key={item.Id} item={item} onSelect={() => openResult(item)} />
              ))}
            </Row>
          ) : null}
      </>
    </div>
  );
}
