import { useNavigate, useParams } from "react-router-dom";
import { useCached } from "../../cache";
import { imageUrl } from "../../media";
import { useSession } from "../../session";
import type { BaseItem } from "../../types";
import { Empty, Img, PosterCard, Row, Spinner, usePageFocus } from "../ui";

/** An actor: who they are, and what of theirs is on the server. */
export function Person() {
  const { id = "" } = useParams();
  const { client } = useSession();
  const navigate = useNavigate();
  const loaded = useCached(client ? `tv:person:${id}` : null, async () => {
    const [person, credits] = await Promise.all([
      client!.item(id),
      client!.items({ includeItemTypes: "Movie,Series", sortBy: "PremiereDate,ProductionYear,SortName", sortOrder: "Descending", limit: 120, slim: true, extra: { PersonIds: id } }),
    ]);
    return { person, credits: credits.Items ?? [] };
  });
  usePageFocus(Boolean(loaded.data));
  if (loaded.error && !loaded.data) return <Empty>{loaded.error}</Empty>;
  if (!loaded.data || !client) return <Spinner />;

  const { person, credits } = loaded.data;
  const movies = credits.filter((item) => item.Type === "Movie");
  const shows = credits.filter((item) => item.Type === "Series");
  const facts = lifeFacts(person);
  const open = (item: BaseItem) => navigate(`/item/${item.Id}`);

  return (
    <div className="page person-page">
      <header className="person-head">
        <div className="person-portrait">
          <span className="card-fallback">{person.Name.slice(0, 1)}</span>
          <Img src={imageUrl(client.auth, person.Id, "Primary", person.ImageTags?.Primary, 0, 400)} />
        </div>
        <div className="person-copy">
          <p className="eyebrow">{[count(movies.length, "movie"), count(shows.length, "show")].filter(Boolean).join(" · ") || "On your server"}</p>
          <h1>{person.Name}</h1>
          {facts ? <p className="meta">{facts}</p> : null}
          {person.Overview ? <p className="overview">{person.Overview}</p> : null}
        </div>
      </header>
      {movies.length ? (
        <Row title="Movies">
          {movies.map((item, index) => (
            <PosterCard key={item.Id} item={item} autoFocus={index === 0} onSelect={() => open(item)} />
          ))}
        </Row>
      ) : null}
      {shows.length ? (
        <Row title="Shows">
          {shows.map((item, index) => (
            <PosterCard key={item.Id} item={item} autoFocus={!movies.length && index === 0} onSelect={() => open(item)} />
          ))}
        </Row>
      ) : null}
      {credits.length === 0 ? <Empty>Nothing with {person.Name} is on your server yet.</Empty> : null}
    </div>
  );
}

const count = (n: number, word: string) => (n ? `${n} ${word}${n === 1 ? "" : "s"}` : "");

function lifeFacts(person: BaseItem) {
  const born = person.PremiereDate ? new Date(person.PremiereDate) : undefined;
  const died = person.EndDate ? new Date(person.EndDate) : undefined;
  const place = person.ProductionLocations?.[0];
  const format = (date: Date) => date.toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" });
  const parts: string[] = [];
  if (born && !Number.isNaN(born.getTime())) {
    const end = died && !Number.isNaN(died.getTime()) ? died : new Date();
    const age = Math.floor((end.getTime() - born.getTime()) / (365.25 * 86_400_000));
    parts.push(`Born ${format(born)}${place ? ` in ${place}` : ""}${died ? "" : ` (age ${age})`}`);
  } else if (place) {
    parts.push(`From ${place}`);
  }
  if (died && !Number.isNaN(died.getTime())) parts.push(`Died ${format(died)}`);
  return parts.join(" · ");
}
