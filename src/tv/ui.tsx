import { useEffect, useRef, useState, type ReactNode } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { useSession } from "../session";
import { usePlayback } from "../playback";
import { episodeCode, formatRuntime, imageUrl, ticksToSeconds } from "../media";
import type { Auth } from "../jellyfin";
import type { BaseItem } from "../types";
import { channelMonogram, channelName, isLiveProgram, programTitle } from "../sports";
import { focusInitial, focusKey } from "./nav";

/** The focused card per page, so Back lands on it again. */
const remembered = new Map<string, string>();

/** Once `ready`, focus what was focused when this page was left, or its first control. */
export function usePageFocus(ready: boolean) {
  const location = useLocation();
  const done = useRef(false);
  useEffect(() => {
    const key = location.key;
    const onFocus = (event: FocusEvent) => {
      const tagged = (event.target as HTMLElement).closest?.("[data-key]");
      const value = tagged?.getAttribute("data-key");
      if (value) remembered.set(key, value);
    };
    document.addEventListener("focusin", onFocus);
    return () => document.removeEventListener("focusin", onFocus);
  }, [location.key]);
  useEffect(() => {
    if (!ready || done.current) return;
    done.current = true;
    // After paint, so the cards are laid out.
    requestAnimationFrame(() => {
      if (!focusKey(remembered.get(location.key))) focusInitial();
    });
  }, [ready, location.key]);
}

/** Image addresses sized for a 1080p TV: never more pixels than shown. */
export function poster(authed: Auth, item: BaseItem) {
  if (item.ImageTags?.Primary) return imageUrl(authed, item.Id, "Primary", item.ImageTags.Primary, 0, 280);
  if (item.SeriesId && item.SeriesPrimaryImageTag) return imageUrl(authed, item.SeriesId, "Primary", item.SeriesPrimaryImageTag, 0, 280);
  return undefined;
}

export function still(authed: Auth, item: BaseItem) {
  if (item.Type === "Episode" && item.ImageTags?.Primary) return imageUrl(authed, item.Id, "Primary", item.ImageTags.Primary, 0, 480);
  if (item.ImageTags?.Thumb) return imageUrl(authed, item.Id, "Thumb", item.ImageTags.Thumb, 0, 480);
  if (item.ParentThumbItemId && item.ParentThumbImageTag) return imageUrl(authed, item.ParentThumbItemId, "Thumb", item.ParentThumbImageTag, 0, 480);
  if (item.BackdropImageTags?.[0]) return imageUrl(authed, item.Id, "Backdrop", item.BackdropImageTags[0], 0, 480);
  if (item.ParentBackdropItemId && item.ParentBackdropImageTags?.[0]) return imageUrl(authed, item.ParentBackdropItemId, "Backdrop", item.ParentBackdropImageTags[0], 0, 480);
  return imageUrl(authed, item.Id, "Primary", item.ImageTags?.Primary, 0, 480);
}

export function backdrop(authed: Auth, item: BaseItem) {
  if (item.BackdropImageTags?.[0]) return imageUrl(authed, item.Id, "Backdrop", item.BackdropImageTags[0], 0, 1280);
  if (item.ParentBackdropItemId && item.ParentBackdropImageTags?.[0]) return imageUrl(authed, item.ParentBackdropItemId, "Backdrop", item.ParentBackdropImageTags[0], 0, 1280);
  return undefined;
}

export function logo(authed: Auth, item: BaseItem) {
  if (item.ImageTags?.Logo) return imageUrl(authed, item.Id, "Logo", item.ImageTags.Logo, 0, 520);
  const parent = item as BaseItem & { ParentLogoItemId?: string; ParentLogoImageTag?: string };
  if (parent.ParentLogoItemId && parent.ParentLogoImageTag) return imageUrl(authed, parent.ParentLogoItemId, "Logo", parent.ParentLogoImageTag, 0, 520);
  return undefined;
}

export function progressOf(item: BaseItem) {
  const played = item.UserData?.PlaybackPositionTicks ?? 0;
  const total = item.RunTimeTicks ?? 0;
  return played > 0 && total > 0 ? Math.min(1, played / total) : 0;
}

export function metaLine(item: BaseItem) {
  const parts: string[] = [];
  if (item.Type === "Episode") parts.push(episodeCode(item));
  if (item.ProductionYear) parts.push(String(item.ProductionYear));
  if (item.OfficialRating) parts.push(item.OfficialRating);
  if (item.RunTimeTicks && item.Type !== "Series") parts.push(formatRuntime(item.RunTimeTicks));
  if (item.CommunityRating) parts.push(`★ ${item.CommunityRating.toFixed(1)}`);
  return parts.filter(Boolean);
}

/** A card or backdrop image. Always visible once the TV draws it: no load-state
 * gate, which on a slow TV could miss the load event and leave it hidden. A
 * broken image hides itself so the title underneath shows instead. */
export function Img({ src, className, alt = "" }: { src?: string; className?: string; alt?: string }) {
  if (!src) return null;
  return (
    <img
      key={src}
      className={className ? `${className} img` : "img"}
      src={src}
      alt={alt}
      decoding="async"
      onError={(event) => {
        event.currentTarget.style.visibility = "hidden";
      }}
    />
  );
}

/** Opens an item the way a TV app should: shows go to their page, things in progress play. */
export function useOpen() {
  const navigate = useNavigate();
  const location = useLocation();
  const { play } = usePlayback();
  return (item: BaseItem, how: "page" | "play" = "page") => {
    // Stopping comes back to where it was started, not to the title's page.
    if (item.Type === "TvChannel") return void play(item, { fromStart: true, returnTo: location.pathname });
    if (how === "play") return void play(item, { resume: true, returnTo: location.pathname });
    navigate(`/item/${item.Id}`);
  };
}

type CardProps = { item: BaseItem; onSelect: () => void; onFocus?: () => void; autoFocus?: boolean };

export function PosterCard({ item, onSelect, onFocus, autoFocus }: CardProps) {
  const { client } = useSession();
  const progress = progressOf(item);
  return (
    <button className="card poster-card" data-key={item.Id} data-autofocus={autoFocus || undefined} onClick={onSelect} onFocus={onFocus}>
      <div className="card-art poster-art">
        <span className="card-fallback">{item.Name}</span>
        {client ? <Img src={poster(client.auth, item)} /> : null}
        {item.UserData?.Played ? <span className="card-check">✓</span> : null}
        {item.UserData?.UnplayedItemCount ? <span className="card-count">{item.UserData.UnplayedItemCount}</span> : null}
        {progress > 0 ? <span className="card-progress"><i style={{ width: `${progress * 100}%` }} /></span> : null}
      </div>
      <span className="card-title">{item.Name}</span>
    </button>
  );
}

export function WideCard({ item, onSelect, onFocus, autoFocus }: CardProps) {
  const { client } = useSession();
  const progress = progressOf(item);
  const episode = item.Type === "Episode";
  const left = progress > 0 ? Math.max(0, ticksToSeconds(item.RunTimeTicks) - ticksToSeconds(item.UserData?.PlaybackPositionTicks)) : 0;
  return (
    <button className="card wide-card" data-key={item.Id} data-autofocus={autoFocus || undefined} onClick={onSelect} onFocus={onFocus}>
      <div className="card-art wide-art">
        <span className="card-fallback">{item.SeriesName ?? item.Name}</span>
        {client ? <Img src={still(client.auth, item)} /> : null}
        {progress > 0 ? <span className="card-progress"><i style={{ width: `${progress * 100}%` }} /></span> : null}
      </div>
      <span className="card-title">{episode ? item.SeriesName : item.Name}</span>
      <span className="card-sub">
        {episode ? `${episodeCode(item)} · ${item.Name}` : item.ProductionYear ?? ""}
        {left > 60 ? ` · ${Math.round(left / 60)} min left` : ""}
      </span>
    </button>
  );
}

export function ChannelCard({ item, onSelect, onFocus }: CardProps) {
  const { client } = useSession();
  const program = item.CurrentProgram;
  const now = Date.now();
  const start = program?.StartDate ? Date.parse(program.StartDate) : 0;
  const end = program?.EndDate ? Date.parse(program.EndDate) : 0;
  const progress = start && end > start ? Math.min(1, Math.max(0, (now - start) / (end - start))) : 0;
  const name = channelName(item.Name);
  const left = end > now ? timeLeft(end - now) : "";
  const title = programTitle(program);
  // A channel whose guide just repeats its name ("NHL NETWORK" on NHL NETWORK) says it once.
  const sameName = !title || title.toLowerCase() === name.toLowerCase();
  return (
    <button className="card channel-card" data-key={item.Id} onClick={onSelect} onFocus={onFocus}>
      <div className="channel-card-body">
        <ChannelMark item={item} auth={client?.auth} />
        <div className="channel-card-text">
          <span className="channel-card-head">
            {isLiveProgram(program) ? <em className="live-dot">LIVE</em> : null}
            <span>{[item.ChannelNumber, sameName ? "" : name].filter(Boolean).join("  ")}</span>
          </span>
          <span className="channel-card-title">{sameName ? name : title}</span>
        </div>
      </div>
      <div className="channel-card-foot">
        <span className="channel-card-bar">
          <i style={{ width: `${progress * 100}%` }} />
        </span>
        <span>{left}</span>
      </div>
    </button>
  );
}

/** A channel's logo on a light tile, or its initials where it has none. */
export function ChannelMark({ item, auth, className = "" }: { item: BaseItem; auth?: Auth; className?: string }) {
  const [failed, setFailed] = useState(false);
  const src = auth && !failed ? imageUrl(auth, item.Id, "Primary", item.ImageTags?.Primary, 0, 240) : undefined;
  if (!src) return <span className={`channel-mark is-monogram ${className}`}>{channelMonogram(item.Name)}</span>;
  return (
    <span className={`channel-mark ${className}`}>
      <img src={src} alt="" onError={() => setFailed(true)} />
    </span>
  );
}

/** "1h 20m left", "12m left", or "Ending" in the last minute. */
function timeLeft(ms: number) {
  const minutes = Math.round(ms / 60_000);
  if (minutes < 1) return "Ending";
  const hours = Math.floor(minutes / 60);
  return `${hours ? `${hours}h ` : ""}${minutes % 60 || !hours ? `${minutes % 60}m` : ""}`.trim() + " left";
}

/** A titled, horizontally scrolling row of cards. */
export function Row({ title, children, top }: { title: string; children: ReactNode; top?: boolean }) {
  return (
    <section className="row" data-row data-top={top || undefined}>
      <h2 className="row-title">{title}</h2>
      <div className="row-track">
        <div className="row-strip" data-track>
          {children}
        </div>
      </div>
    </section>
  );
}

export function Spinner({ label }: { label?: string }) {
  return (
    <div className="spinner-wrap" role="status">
      <span className="spinner" />
      {label ? <span>{label}</span> : null}
    </div>
  );
}

export function Empty({ children }: { children: ReactNode }) {
  return <div className="empty">{children}</div>;
}
