import type {
  ActiveSession,
  BaseItem,
  ItemList,
  MediaSegment,
  PlaybackInfo,
  RemoteSession,
  SeerrRequestPage,
  SeerrResult,
  SeerrSearch,
  SeerrTv,
  SyncGroup,
} from "./types";
import { deviceProfile, previewProfile } from "./profile";

export type Auth = {
  server: string;
  token: string;
  userId: string;
  deviceId: string;
};

export class ApiError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

const CLIENT = "Finplay";
export const VERSION = "0.3.37";
let device = "Desktop";

/** Names this computer in other apps' "Play on" lists. Header values must be
 * plain ASCII, so curly quotes are straightened and anything else dropped. */
export function setDeviceName(name: string) {
  const clean = name
    .replace(/[\u2018\u2019]/g, "'")
    .replace(/[^\x20-\x7e]/g, "")
    .replace(/"/g, "")
    .trim();
  if (clean) device = clean;
}

export function normalizeServer(input: string) {
  // The box starts as "http://", so typing a full address after it doubles the scheme.
  const trimmed = input
    .trim()
    .replace(/\/+$/, "")
    .replace(/^(?:https?:\/\/)+(https?:\/\/)/i, "$1");
  if (!/^https?:\/\//i.test(trimmed)) {
    throw new Error("Server address needs to start with http:// or https://");
  }
  return trimmed;
}

function authHeader(deviceId: string, token?: string) {
  const tokenPart = token ? `, Token="${token}"` : "";
  return `MediaBrowser Client="${CLIENT}", Device="${device}", DeviceId="${deviceId}", Version="${VERSION}"${tokenPart}`;
}

/** How long to wait for a server's answer to start before giving up. Without
 * this a server that accepts the connection but never replies leaves pages
 * loading forever (WebView2 waits minutes). Only the wait for the response
 * headers is timed, so a large body on a slow link still finishes. */
const REQUEST_TIMEOUT = 30_000;
/** Opening a live TV tuner or querying a big playback history can take a while. */
const SLOW_REQUEST_TIMEOUT = 120_000;

/** The guide preview is a thumbnail; this is plenty and light on the server. */
const PREVIEW_BITRATE = 1_500_000;

const LIST_FIELDS ="Overview,Genres,CommunityRating,OfficialRating,RunTimeTicks,ChildCount,PrimaryImageAspectRatio";
/** Enough for poster and wide cards; overviews and genres are only shown in heroes and details. */
const CARD_FIELDS = "ChildCount,PrimaryImageAspectRatio,Genres";

export type PublicInfo = { Id?: string; ServerName?: string; LocalAddress?: string };

export type ItemFilters = { Genres?: string[]; Tags?: string[]; OfficialRatings?: string[]; Years?: number[] };

/** Unauthenticated, so it is safe to ask an address before trusting it with a token. */
export async function publicInfo(server: string, timeoutMs: number): Promise<PublicInfo | null> {
  const abort = new AbortController();
  const timer = window.setTimeout(() => abort.abort(), timeoutMs);
  try {
    const response = await fetch(`${server}/System/Info/Public`, { signal: abort.signal, headers: { Accept: "application/json" } });
    return response.ok ? ((await response.json()) as PublicInfo) : null;
  } catch {
    return null;
  } finally {
    window.clearTimeout(timer);
  }
}

export class Jellyfin {
  constructor(
    readonly auth: Auth,
    private onUnauthorized: () => void,
  ) {}

  private static async anonymous(server: string, deviceId: string, path: string, body?: unknown) {
    try {
      return await fetch(`${server}${path}`, {
        method: body ? "POST" : "GET",
        headers: {
          Authorization: authHeader(deviceId),
          Accept: "application/json",
          ...(body ? { "Content-Type": "application/json" } : {}),
        },
        body: body ? JSON.stringify(body) : undefined,
      });
    } catch {
      throw new Error("Could not reach that server. Check the address.");
    }
  }

  static async login(server: string, username: string, password: string, deviceId: string) {
    const response = await Jellyfin.anonymous(server, deviceId, "/Users/AuthenticateByName", { Username: username, Pw: password });
    if (!response.ok) {
      if (response.status === 401) throw new Error("That username or password was not accepted.");
      throw new Error(`Could not reach the server (${response.status}).`);
    }
    return Jellyfin.signedIn(response);
  }

  static async publicUsers(server: string, deviceId: string) {
    const response = await Jellyfin.anonymous(server, deviceId, "/Users/Public");
    if (!response.ok) return [];
    return (await response.json()) as { Id: string; Name: string; PrimaryImageTag?: string; HasPassword?: boolean }[];
  }

  static async quickConnectStart(server: string, deviceId: string) {
    const enabled = await Jellyfin.anonymous(server, deviceId, "/QuickConnect/Enabled");
    if (!enabled.ok || (await enabled.json()) !== true) throw new Error("Quick Connect is turned off on this server. An admin can enable it in Dashboard → General.");
    const response = await fetch(`${server}/QuickConnect/Initiate`, { method: "POST", headers: { Authorization: authHeader(deviceId), Accept: "application/json" } });
    if (!response.ok) throw new Error(`Quick Connect could not start (${response.status}).`);
    return (await response.json()) as { Secret: string; Code: string };
  }

  static async quickConnectReady(server: string, deviceId: string, secret: string) {
    const response = await Jellyfin.anonymous(server, deviceId, `/QuickConnect/Connect?${new URLSearchParams({ Secret: secret })}`);
    if (response.status === 404) throw new Error("That code expired. Start again for a new one.");
    if (!response.ok) return false;
    return ((await response.json()) as { Authenticated?: boolean }).Authenticated === true;
  }

  static async quickConnectLogin(server: string, deviceId: string, secret: string) {
    const response = await Jellyfin.anonymous(server, deviceId, "/Users/AuthenticateWithQuickConnect", { Secret: secret });
    if (!response.ok) throw new Error(`Quick Connect sign-in failed (${response.status}).`);
    return Jellyfin.signedIn(response);
  }

  private static async signedIn(response: Response) {
    const body = (await response.json()) as {
      AccessToken: string;
      User: { Id: string; Name: string; PrimaryImageTag?: string; Policy?: { IsAdministrator?: boolean } };
    };
    return {
      token: body.AccessToken,
      userId: body.User.Id,
      username: body.User.Name,
      imageTag: body.User.PrimaryImageTag,
      isAdmin: body.User.Policy?.IsAdministrator === true,
    };
  }

  async quickConnectAuthorize(code: string) {
    const params = new URLSearchParams({ code: code.trim(), userId: this.auth.userId });
    await this.send("POST", `/QuickConnect/Authorize?${params}`);
  }

  async signOut() {
    await this.send("POST", "/Sessions/Logout");
  }

  me() {
    return this.json<{ Name: string; Id: string; PrimaryImageTag?: string; Policy?: { IsAdministrator?: boolean } }>("/Users/Me");
  }

  async serverName() {
    const info = await this.json<{ ServerName?: string }>("/System/Info/Public");
    return info.ServerName?.trim() || "";
  }

  views() {
    return this.json<ItemList>(`/Users/${this.auth.userId}/Views`);
  }

  resume() {
    return this.json<ItemList>(
      `/Users/${this.auth.userId}/Items/Resume?Limit=24&MediaTypes=Video&Fields=${LIST_FIELDS}&EnableImageTypes=Primary,Backdrop,Thumb,Logo&ImageTypeLimit=1`,
    );
  }

  nextUp(seriesId?: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Limit: "24",
      Fields: LIST_FIELDS,
      EnableImageTypes: "Primary,Backdrop,Thumb,Logo",
      ImageTypeLimit: "1",
    });
    if (seriesId) params.set("SeriesId", seriesId);
    return this.json<ItemList>(`/Shows/NextUp?${params}`);
  }

  /** Episodes airing from today on, including ones not on the server yet. */
  upcoming(limit = 300) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Limit: String(limit),
      Fields: "PremiereDate",
      EnableImageTypes: "Primary,Backdrop,Thumb",
      ImageTypeLimit: "1",
    });
    return this.json<ItemList>(`/Shows/Upcoming?${params}`);
  }

  latest(parentId?: string, includeItemTypes?: string) {
    const params = new URLSearchParams({
      Limit: "18",
      Fields: LIST_FIELDS,
      EnableImageTypes: "Primary,Backdrop,Thumb,Logo",
      ImageTypeLimit: "1",
    });
    if (parentId) params.set("ParentId", parentId);
    if (includeItemTypes) params.set("IncludeItemTypes", includeItemTypes);
    return this.json<BaseItem[]>(`/Users/${this.auth.userId}/Items/Latest?${params}`);
  }

  items(options: {
    parentId?: string;
    includeItemTypes?: string;
    sortBy?: string;
    sortOrder?: string;
    startIndex?: number;
    limit?: number;
    filters?: string;
    searchTerm?: string;
    recursive?: boolean;
    genres?: string;
    years?: string;
    /** Extra Jellyfin query parameters such as MinCommunityRating. */
    extra?: Record<string, string>;
    /** Only what cards draw, for rows and grids. */
    slim?: boolean;
  }) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Recursive: String(options.recursive ?? true),
      Fields: options.slim ? CARD_FIELDS : LIST_FIELDS,
      Limit: String(options.limit ?? 60),
      StartIndex: String(options.startIndex ?? 0),
      EnableImageTypes: options.slim ? "Primary,Backdrop,Thumb" : "Primary,Backdrop,Thumb,Logo",
      ImageTypeLimit: "1",
    });
    if (options.parentId) params.set("ParentId", options.parentId);
    if (options.includeItemTypes) params.set("IncludeItemTypes", options.includeItemTypes);
    if (options.sortBy) params.set("SortBy", options.sortBy);
    if (options.sortOrder) params.set("SortOrder", options.sortOrder);
    if (options.filters) params.set("Filters", options.filters);
    if (options.searchTerm) params.set("SearchTerm", options.searchTerm);
    if (options.genres) params.set("Genres", options.genres);
    if (options.years) params.set("Years", options.years);
    for (const [name, value] of Object.entries(options.extra ?? {})) params.set(name, value);
    return this.json<ItemList>(`/Users/${this.auth.userId}/Items?${params}`);
  }

  genres(parentId: string | undefined, includeItemTypes: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      IncludeItemTypes: includeItemTypes,
      SortBy: "SortName",
      Recursive: "true",
    });
    if (parentId) params.set("ParentId", parentId);
    return this.json<ItemList>(`/Genres?${params}`);
  }

  /** Genres with their artwork and how many titles each holds, for a library's Genres tab. */
  genreTiles(parentId: string, includeItemTypes: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      ParentId: parentId,
      IncludeItemTypes: includeItemTypes,
      SortBy: "SortName",
      Recursive: "true",
      Fields: "ItemCounts",
      EnableImageTypes: "Primary",
      ImageTypeLimit: "1",
    });
    return this.json<ItemList>(`/Genres?${params}`);
  }

  /** The ratings, tags and years present in a library. Tags can run to thousands. */
  itemFilters(parentId: string, includeItemTypes: string) {
    const params = new URLSearchParams({ UserId: this.auth.userId, ParentId: parentId, IncludeItemTypes: includeItemTypes });
    return this.json<ItemFilters>(`/Items/Filters?${params}`);
  }

  /** Studios matching a search; a movie library can have thousands, so it is never listed whole. */
  studios(parentId: string, includeItemTypes: string, searchTerm: string, limit = 24) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      ParentId: parentId,
      IncludeItemTypes: includeItemTypes,
      Recursive: "true",
      SearchTerm: searchTerm,
      SortBy: "SortName",
      Limit: String(limit),
      EnableImages: "false",
    });
    return this.json<ItemList>(`/Studios?${params}`);
  }

  /** Admin only. Sessions with something playing right now. */
  async nowPlaying() {
    const sessions = await this.json<ActiveSession[]>("/Sessions?ActiveWithinSeconds=960");
    return sessions.filter((session) => session.NowPlayingItem);
  }

  /**
   * Admin only. Runs a read-only query against the Playback Reporting plugin's
   * PlaybackActivity table. User ids come back as user names.
   */
  async playbackQuery(sql: string) {
    const body = await this.json<{ colums?: string[]; results?: string[][]; message?: string }>(
      "/user_usage_stats/submit_custom_query",
      {
        CustomQueryString: sql,
        ReplaceUserId: true,
      },
      SLOW_REQUEST_TIMEOUT,
    );
    if (body.message) throw new Error(body.message);
    return body.results ?? [];
  }

  async itemsByIds(ids: string[]) {
    if (ids.length === 0) return [];
    const list = await this.items({ limit: ids.length, extra: { Ids: ids.join(",") } });
    return list.Items ?? [];
  }

  similar(id: string, limit = 20) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Limit: String(limit),
      Fields: CARD_FIELDS,
      EnableImageTypes: "Primary,Backdrop,Thumb",
      ImageTypeLimit: "1",
    });
    return this.json<ItemList>(`/Items/${id}/Similar?${params}`);
  }

  item(id: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Fields:
        "Overview,Genres,People,Studios,MediaSources,MediaStreams,OfficialRating,CommunityRating,CriticRating,RunTimeTicks,ChildCount,Taglines,PremiereDate,EndDate,Status,Trickplay,ProductionLocations,LocalTrailerCount,RemoteTrailers",
    });
    return this.json<BaseItem>(`/Users/${this.auth.userId}/Items/${id}?${params}`);
  }

  localTrailers(id: string) {
    return this.json<BaseItem[]>(`/Items/${id}/LocalTrailers?${new URLSearchParams({ userId: this.auth.userId })}`);
  }

  /** Behind the scenes, deleted scenes, featurettes and other extras. Trailers come from `localTrailers`. */
  async specialFeatures(id: string) {
    try {
      return await this.json<BaseItem[]>(`/Items/${id}/SpecialFeatures?${new URLSearchParams({ userId: this.auth.userId })}`);
    } catch (err) {
      // Servers before 10.9 only have the per-user path.
      if (err instanceof ApiError && err.status === 404) return this.json<BaseItem[]>(`/Users/${this.auth.userId}/Items/${id}/SpecialFeatures`);
      throw err;
    }
  }

  /** Theme songs for a title, or its series' for a season or episode. */
  async themeSongs(id: string) {
    const params = new URLSearchParams({ userId: this.auth.userId, InheritFromParent: "true" });
    return (await this.json<ItemList>(`/Items/${id}/ThemeSongs?${params}`)).Items ?? [];
  }

  /** The folders holding an item, nearest first, up to its library and the root. */
  ancestors(id: string) {
    return this.json<BaseItem[]>(`/Items/${id}/Ancestors?${new URLSearchParams({ userId: this.auth.userId })}`);
  }

  seasons(seriesId: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Fields: "Overview,ChildCount,PrimaryImageAspectRatio",
      EnableImageTypes: "Primary,Thumb,Backdrop",
      EnableUserData: "true",
    });
    return this.json<ItemList>(`/Shows/${seriesId}/Seasons?${params}`);
  }

  episodes(seriesId: string, seasonId: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      SeasonId: seasonId,
      Fields: "Overview,RunTimeTicks,PrimaryImageAspectRatio,PremiereDate",
      EnableImageTypes: "Primary,Thumb,Backdrop",
      EnableUserData: "true",
    });
    return this.json<ItemList>(`/Shows/${seriesId}/Episodes?${params}`);
  }

  async nextEpisode(episode: BaseItem): Promise<BaseItem | undefined> {
    if (episode.Type !== "Episode" || !episode.SeriesId || episode.ExtraType) return undefined;
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      StartItemId: episode.Id,
      Limit: "2",
      Fields: "Overview,RunTimeTicks,PrimaryImageAspectRatio",
      EnableImageTypes: "Primary,Thumb,Backdrop",
      EnableUserData: "true",
    });
    const list = await this.json<ItemList>(`/Shows/${episode.SeriesId}/Episodes?${params}`);
    const items = list.Items ?? [];
    return items[0]?.Id === episode.Id ? items[1] : undefined;
  }

  /** Intro, credits and recap markers. Empty on servers without segment providers. */
  async segments(itemId: string): Promise<MediaSegment[]> {
    try {
      const list = await this.json<{ Items?: MediaSegment[] }>(`/MediaSegments/${itemId}`);
      return list.Items ?? [];
    } catch {
      return [];
    }
  }

  setFavorite(itemId: string, favorite: boolean) {
    return this.send(favorite ? "POST" : "DELETE", `/UserFavoriteItems/${itemId}?userId=${this.auth.userId}`);
  }

  /** This user's playlists; Jellyfin keeps them private unless shared. */
  playlists() {
    const params = new URLSearchParams({
      IncludeItemTypes: "Playlist",
      Recursive: "true",
      SortBy: "SortName",
      Fields: "ChildCount,DateCreated,CumulativeRunTimeTicks",
      EnableImageTypes: "Primary,Thumb,Backdrop",
      ImageTypeLimit: "1",
    });
    return this.json<ItemList>(`/Users/${this.auth.userId}/Items?${params}`);
  }

  /** Entries in order. Each carries a `PlaylistItemId` for moving and removing it. */
  playlistItems(playlistId: string) {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      Fields: "RunTimeTicks,PrimaryImageAspectRatio,ProductionYear",
      EnableImageTypes: "Primary,Thumb,Backdrop",
      ImageTypeLimit: "1",
      EnableUserData: "true",
    });
    return this.json<ItemList>(`/Playlists/${playlistId}/Items?${params}`);
  }

  createPlaylist(name: string, ids: string[]) {
    return this.json<{ Id: string }>("/Playlists", { Name: name, Ids: ids, UserId: this.auth.userId, IsPublic: false });
  }

  /** A series or season adds every episode in it. */
  async addToPlaylist(playlistId: string, ids: string[]) {
    const params = new URLSearchParams({ Ids: ids.join(","), UserId: this.auth.userId });
    await this.send("POST", `/Playlists/${playlistId}/Items?${params}`);
  }

  async removeFromPlaylist(playlistId: string, entryIds: string[]) {
    await this.send("DELETE", `/Playlists/${playlistId}/Items?${new URLSearchParams({ EntryIds: entryIds.join(",") })}`);
  }

  async movePlaylistItem(playlistId: string, entryId: string, index: number) {
    await this.send("POST", `/Playlists/${playlistId}/Items/${entryId}/Move/${index}`);
  }

  async renamePlaylist(playlistId: string, name: string) {
    await this.send("POST", `/Playlists/${playlistId}`, { Name: name });
  }

  async deletePlaylist(playlistId: string) {
    await this.send("DELETE", `/Items/${playlistId}`);
  }

  setPlayed(itemId: string, played: boolean) {
    return this.send(played ? "POST" : "DELETE", `/UserPlayedItems/${itemId}?userId=${this.auth.userId}`);
  }

  /** Results are drawn as cards and never paged, so skip overviews and the match count. */
  search(term: string, includeItemTypes: string, limit = 24) {
    return this.items({ searchTerm: term, includeItemTypes, limit, slim: true, extra: { EnableTotalRecordCount: "false" } });
  }

  /** `direct: false` asks for a server stream, which can switch audio or burn in subtitles. */
  playbackInfo(
    itemId: string,
    options: { startTicks: number; mediaSourceId?: string; audioIndex?: number; subtitleIndex?: number; maxBitrate: number; direct?: boolean },
  ) {
    // Some servers only read the stream indexes from the query.
    const query = new URLSearchParams();
    if (options.audioIndex !== undefined && options.audioIndex >= 0) query.set("AudioStreamIndex", String(options.audioIndex));
    if (options.subtitleIndex !== undefined) query.set("SubtitleStreamIndex", String(options.subtitleIndex));
    const search = query.toString();
    return this.json<PlaybackInfo>(
      `/Items/${itemId}/PlaybackInfo${search ? `?${search}` : ""}`,
      {
        UserId: this.auth.userId,
        MaxStreamingBitrate: options.maxBitrate,
        StartTimeTicks: options.startTicks,
        AutoOpenLiveStream: true,
        EnableDirectPlay: options.direct ?? true,
        EnableDirectStream: options.direct ?? true,
        EnableTranscoding: true,
        MediaSourceId: options.mediaSourceId,
        AudioStreamIndex: options.audioIndex !== undefined && options.audioIndex >= 0 ? options.audioIndex : undefined,
        SubtitleStreamIndex: options.subtitleIndex,
        DeviceProfile: deviceProfile(options.maxBitrate),
      },
      SLOW_REQUEST_TIMEOUT,
    );
  }

  /** A small HLS copy of a live channel, whatever this device would play itself, for the guide's preview. */
  livePreview(channelId: string) {
    return this.json<PlaybackInfo>(
      `/Items/${channelId}/PlaybackInfo`,
      {
        UserId: this.auth.userId,
        MaxStreamingBitrate: PREVIEW_BITRATE,
        AutoOpenLiveStream: true,
        EnableDirectPlay: false,
        EnableDirectStream: false,
        EnableTranscoding: true,
        DeviceProfile: previewProfile(PREVIEW_BITRATE),
      },
      SLOW_REQUEST_TIMEOUT,
    );
  }

  /** Gives a live channel's tuner back. Streams opened for a preview are never reported, so nothing else closes them. */
  async closeLiveStream(liveStreamId: string) {
    await this.send("POST", `/LiveStreams/Close?${new URLSearchParams({ liveStreamId })}`);
  }

  /** Ends the server's transcode for a stream this device has moved off. */
  async stopEncoding(playSessionId: string) {
    const params = new URLSearchParams({ DeviceId: this.auth.deviceId, PlaySessionId: playSessionId });
    await this.send("DELETE", `/Videos/ActiveEncodings?${params}`);
  }

  syncGroups() {
    return this.json<SyncGroup[]>("/SyncPlay/List");
  }

  async sync(action: string, body?: Record<string, unknown>) {
    await this.send("POST", `/SyncPlay/${action}`, body ?? {});
  }

  utcTime() {
    return this.json<{ RequestReceptionTime: string; ResponseTransmissionTime: string }>("/GetUtcTime");
  }

  /** The server push socket. The token rides in the query because browsers can't set socket headers. */
  socketUrl() {
    const params = new URLSearchParams({ ApiKey: this.auth.token, deviceId: this.auth.deviceId });
    return `${this.auth.server.replace(/^http/i, "ws")}/socket?${params}`;
  }

  liveChannels() {
    const params = new URLSearchParams({
      UserId: this.auth.userId,
      AddCurrentProgram: "true",
      EnableImageTypes: "Primary,Thumb,Backdrop",
      EnableUserData: "true",
      Fields: "PrimaryImageAspectRatio,Overview",
      Limit: "500",
    });
    return this.json<ItemList>(`/LiveTv/Channels?${params}`);
  }

  livePrograms(channelIds: string[], start: Date, end: Date) {
    return this.json<ItemList>(
      "/LiveTv/Programs",
      {
        UserId: this.auth.userId,
        ChannelIds: channelIds,
        MinEndDate: start.toISOString(),
        MaxStartDate: end.toISOString(),
        SortBy: ["StartDate"],
        EnableImages: true,
        EnableImageTypes: ["Primary", "Thumb"],
        Fields: ["Overview"],
        EnableTotalRecordCount: false,
        Limit: 5000,
      },
      SLOW_REQUEST_TIMEOUT,
    );
  }

  report(event: "start" | "progress" | "stop", body: Record<string, unknown>) {
    const path =
      event === "start" ? "/Sessions/Playing" : event === "progress" ? "/Sessions/Playing/Progress" : "/Sessions/Playing/Stopped";
    return this.send("POST", path, body);
  }

  /** Tells the server other clients may send titles here and control playback. */
  capabilities(commands: string[]) {
    return this.send("POST", "/Sessions/Capabilities/Full", {
      PlayableMediaTypes: ["Video", "Audio"],
      SupportedCommands: commands,
      SupportsMediaControl: true,
      SupportsPersistentIdentifier: true,
    });
  }

  /**
   * Every other app signed in as this user, whether or not it accepts remote
   * control right now. Asked without `ControllableByUserId`: with it the server
   * drops the ones that can't be controlled, so there'd be no telling a device
   * that is missing from one that is there but not listening. The server's own
   * per-user limit doesn't apply to administrators (or anyone allowed to control
   * other users) anyway, who get every user's devices back, so the list is cut
   * down to this user's here.
   */
  async mySessions() {
    const sessions = await this.json<RemoteSession[]>(`/Sessions?${new URLSearchParams({ ActiveWithinSeconds: "1800" })}`);
    // Ids come back with or without dashes depending on the server.
    const plain = (id?: string) => (id ?? "").replace(/-/g, "").toLowerCase();
    const same = (id?: string) => plain(id) !== "" && plain(id) === plain(this.auth.userId);
    const mine = (session: RemoteSession) => same(session.UserId) || (session.AdditionalUsers ?? []).some((user) => same(user.UserId));
    return sessions.filter((session) => session.DeviceId !== this.auth.deviceId && mine(session));
  }

  /** Other clients signed in as this user that accept remote control. */
  async remoteSessions() {
    return (await this.mySessions()).filter((session) => session.SupportsRemoteControl);
  }

  remotePlay(sessionId: string, itemId: string, startTicks: number, mediaSourceId?: string) {
    const params = new URLSearchParams({ playCommand: "PlayNow", itemIds: itemId, startPositionTicks: String(Math.round(startTicks)) });
    if (mediaSourceId) params.set("mediaSourceId", mediaSourceId);
    return this.send("POST", `/Sessions/${sessionId}/Playing?${params}`);
  }

  remotePlaystate(sessionId: string, command: "Pause" | "Unpause" | "PlayPause" | "Stop" | "Seek", seekTicks?: number) {
    const query = command === "Seek" ? `?${new URLSearchParams({ seekPositionTicks: String(Math.round(seekTicks ?? 0)) })}` : "";
    return this.send("POST", `/Sessions/${sessionId}/Playing/${command}${query}`);
  }

  remoteCommand(sessionId: string, name: string, args: Record<string, string> = {}) {
    return this.send("POST", `/Sessions/${sessionId}/Command`, { Name: name, Arguments: args });
  }

  /** A signed request for callers that build their own paths, such as the admin dashboard.
   * A 401 here doesn't sign out: Jellyfin also answers 401 for libraries the user can't open. */
  request(method: string, path: string, body?: unknown) {
    return this.send(method, path, body, undefined, false);
  }

  seerrUserStatus() {
    return this.seerr<{ active: boolean; userFound: boolean }>("/user-status");
  }

  seerrSearch(query: string) {
    return this.seerr<SeerrSearch>(`/search?query=${encodeURIComponent(query)}`);
  }

  seerrDiscover(list: string, page = 1) {
    return this.seerr<SeerrSearch>(`/discover/${list}?page=${page}`);
  }

  seerrRequests(take: number, skip: number) {
    return this.seerr<SeerrRequestPage>(`/request?take=${take}&skip=${skip}&sort=added`);
  }

  seerrMovie(tmdbId: number) {
    return this.seerr<SeerrResult>(`/movie/${tmdbId}`);
  }

  seerrTv(tmdbId: number) {
    return this.seerr<SeerrTv>(`/tv/${tmdbId}`);
  }

  seerrRequest(body: { mediaType: "movie" | "tv"; mediaId: number; seasons?: number[] }) {
    return this.seerr<unknown>("/request", body);
  }

  private async seerr<T>(path: string, body?: unknown): Promise<T> {
    const response = await this.send(body ? "POST" : "GET", `/JellyfinEnhanced/jellyseerr${path}`, body, {
      "X-Jellyfin-User-Id": this.auth.userId,
    });
    return (await response.json()) as T;
  }

  private async json<T>(path: string, body?: unknown, timeoutMs = REQUEST_TIMEOUT): Promise<T> {
    const response = await this.send(body ? "POST" : "GET", path, body, undefined, true, timeoutMs);
    return (await response.json()) as T;
  }

  private async send(method: string, path: string, body?: unknown, extraHeaders?: Record<string, string>, signOutOn401 = true, timeoutMs = REQUEST_TIMEOUT) {
    let response: Response;
    const abort = new AbortController();
    let timedOut = false;
    const timer = window.setTimeout(() => {
      timedOut = true;
      abort.abort();
    }, timeoutMs);
    try {
      response = await fetch(`${this.auth.server}${path}`, {
        method,
        headers: {
          Authorization: authHeader(this.auth.deviceId, this.auth.token),
          Accept: "application/json",
          ...(body ? { "Content-Type": "application/json" } : {}),
          ...extraHeaders,
        },
        body: body ? JSON.stringify(body) : undefined,
        signal: abort.signal,
      });
    } catch {
      throw new Error(timedOut ? "The Jellyfin server took too long to answer." : "Could not reach the Jellyfin server.");
    } finally {
      window.clearTimeout(timer);
    }
    if (response.status === 401) {
      if (!signOutOn401) throw new ApiError(401, "The server didn't allow that.");
      this.onUnauthorized();
      throw new ApiError(401, "The server session expired. Sign in again.");
    }
    if (!response.ok) {
      throw new ApiError(response.status, `The server returned ${response.status}.`);
    }
    return response;
  }
}
