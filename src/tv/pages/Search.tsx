import { useEffect, useState } from "react";
import { useSession } from "../../session";
import type { BaseItem } from "../../types";
import { Empty, PosterCard, Row, Spinner, useOpen, usePageFocus, WideCard } from "../ui";

let lastTerm = "";

export function Search() {
  const { client } = useSession();
  const open = useOpen();
  const [term, setTerm] = useState(lastTerm);
  const [results, setResults] = useState<{ term: string; titles: BaseItem[]; episodes: BaseItem[] } | null>(null);
  const [busy, setBusy] = useState(false);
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
      {busy && !results ? <Spinner /> : null}
      {results && !results.titles.length && !results.episodes.length ? <Empty>Nothing found for “{results.term}”.</Empty> : null}
      {results?.titles.length ? (
        <Row title="Movies and shows">
          {results.titles.map((item) => (
            <PosterCard key={item.Id} item={item} onSelect={() => open(item)} />
          ))}
        </Row>
      ) : null}
      {results?.episodes.length ? (
        <Row title="Episodes">
          {results.episodes.map((item) => (
            <WideCard key={item.Id} item={item} onSelect={() => open(item)} />
          ))}
        </Row>
      ) : null}
    </div>
  );
}
