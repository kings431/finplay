// A tiny stand-in for a Jellyfin server, so the iOS app can be built and checked in the
// simulator without anyone's real server or sign-in.
//
//   node ios/DevServer/server.mjs        (listens on http://localhost:8096)
//
// Sign in with any username; the password "demo" (or none) is accepted. Needs ffmpeg once, to
// make the test video under .cache/.

import http from "node:http";
import crypto from "node:crypto";
import zlib from "node:zlib";
import { execFileSync } from "node:child_process";
import { createReadStream, existsSync, mkdirSync, readFileSync, statSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const PORT = Number(process.env.PORT || 8096);
const here = dirname(fileURLToPath(import.meta.url));
const cache = join(here, ".cache");
const USER = { Id: "0a1b2c3d4e5f60718293a4b5c6d7e8f9", Name: "demo" };
const TICKS = 10_000_000;

// ---- test video (HLS) -------------------------------------------------------------------
mkdirSync(cache, { recursive: true });
if (!existsSync(join(cache, "main.m3u8"))) {
  console.log("Making the test video…");
  execFileSync(
    "ffmpeg",
    ["-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "180",
      "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-g", "48", "-c:a", "aac", "-f", "hls", "-hls_time", "4",
      "-hls_playlist_type", "vod", "-hls_segment_filename", join(cache, "seg%03d.ts"), join(cache, "main.m3u8")],
    { stdio: "inherit" },
  );
}

// A small MP4 for direct play and downloads.
if (!existsSync(join(cache, "movie.mp4"))) {
  execFileSync(
    "ffmpeg",
    ["-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=854x480:rate=24", "-f", "lavfi", "-i", "sine=frequency=330", "-t", "45", "-c:v", "libx264", "-preset", "veryfast",
      "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", join(cache, "movie.mp4")],
    { stdio: "inherit" },
  );
}

// ---- sample library ---------------------------------------------------------------------
const hash = (text) => [...text].reduce((total, char) => (total * 31 + char.charCodeAt(0)) >>> 0, 7);
const id = (kind, n) => `${kind}${String(n).padStart(3, "0")}`.padEnd(32, "0");
const GENRES = ["Action", "Comedy", "Drama", "Sci-Fi", "Thriller", "Animation", "Documentary", "Family"];
const WORDS = ["Midnight", "Harbor", "Echo", "Summit", "Paper", "Velvet", "Ember", "Orbit", "Granite", "Lantern", "Meridian", "Willow", "Static", "Copper", "Tundra", "Mirage", "Cascade", "Harvest", "Signal", "Ironwood"];
const NOUNS = ["Run", "Line", "Garden", "Protocol", "Crossing", "Letters", "Divide", "Season", "Tide", "Code", "Road", "Hour"];
const lorem = "A tense, funny and unexpectedly warm story about people who run out of time and make the most of what is left. Filmed on location with a cast of newcomers and familiar faces.";
const tag = (name) => `t${hash(name).toString(16)}`;

function base(extra) {
  return { ServerId: "mock", ImageTags: { Primary: tag(extra.Name) }, BackdropImageTags: [tag(extra.Name + "b")], PrimaryImageAspectRatio: 0.6667, ...extra };
}

const movies = Array.from({ length: 36 }, (_, n) => {
  const name = `${WORDS[n % WORDS.length]} ${NOUNS[(n * 5) % NOUNS.length]}`;
  const progress = n % 7 === 0 ? 0.35 : 0;
  return base({
    Id: id("m", n), Name: name, Type: "Movie", MediaType: "Video", ProductionYear: 1985 + ((n * 7) % 41), CommunityRating: 5.5 + ((n * 3) % 40) / 10,
    CriticRating: 50 + ((n * 11) % 50), OfficialRating: ["PG", "PG-13", "R", "G"][n % 4], RunTimeTicks: (5400 + ((n * 97) % 3600)) * TICKS,
    Genres: [GENRES[n % GENRES.length], GENRES[(n + 3) % GENRES.length]], Overview: lorem, Taglines: ["Some stories find you."],
    UserData: { Played: n % 5 === 1, IsFavorite: n % 9 === 0, PlaybackPositionTicks: Math.round(progress * 6000 * TICKS), PlayedPercentage: progress * 100 },
    People: [{ Name: "Alex Rivera", Type: "Actor", Role: "Lead" }, { Name: "Sam Okafor", Type: "Director" }],
    Studios: [{ Name: "Northlight Pictures" }],
  });
});

const shows = [];
const seasons = [];
const episodes = [];
for (let n = 0; n < 8; n++) {
  const name = `${WORDS[(n * 3 + 2) % WORDS.length]} ${["Heights", "Falls", "County", "Station", "Bay"][n % 5]}`;
  const sid = id("s", n);
  shows.push(base({
    Id: sid, Name: name, Type: "Series", ProductionYear: 2005 + n * 2, CommunityRating: 7 + (n % 3) / 2, OfficialRating: "TV-14", Genres: [GENRES[(n + 1) % GENRES.length], "Drama"],
    Overview: lorem, Status: n % 2 ? "Continuing" : "Ended", ChildCount: 2, UserData: { UnplayedItemCount: 9, Played: false, IsFavorite: n === 2 },
  }));
  for (let season = 1; season <= 2; season++) {
    const seasonId = id(`n${n}${season}`, 0);
    seasons.push(base({ Id: seasonId, Name: `Season ${season}`, Type: "Season", SeriesId: sid, SeriesName: name, IndexNumber: season, ChildCount: 6, UserData: { UnplayedItemCount: 6 } }));
    for (let ep = 1; ep <= 6; ep++) {
      episodes.push(base({
        Id: id(`e${n}${season}${ep}`, 0), Name: `${NOUNS[(ep * 3 + n) % NOUNS.length]} ${ep}`, Type: "Episode", MediaType: "Video", SeriesId: sid, SeriesName: name, SeasonId: seasonId,
        SeasonName: `Season ${season}`, IndexNumber: ep, ParentIndexNumber: season, RunTimeTicks: 2700 * TICKS, Overview: lorem, ProductionYear: 2005 + n * 2,
        PremiereDate: new Date(Date.UTC(2020 + season, ep, 1)).toISOString(), UserData: { Played: season === 1 && ep < 3, PlaybackPositionTicks: ep === 3 && season === 1 ? 900 * TICKS : 0, PlayedPercentage: ep === 3 && season === 1 ? 33 : 0 },
        PrimaryImageAspectRatio: 1.7778,
      }));
    }
  }
}
const library = [...movies, ...shows, ...seasons, ...episodes];
const byId = new Map(library.map((item) => [item.Id, item]));
const MOVIES_LIB = id("lm", 0);
const SHOWS_LIB = id("ls", 0);
const TV_LIB = id("lt", 0);
const views = [
  { Id: MOVIES_LIB, Name: "Movies", Type: "CollectionFolder", CollectionType: "movies", ImageTags: {} },
  { Id: SHOWS_LIB, Name: "Shows", Type: "CollectionFolder", CollectionType: "tvshows", ImageTags: {} },
  { Id: TV_LIB, Name: "Live TV", Type: "UserView", CollectionType: "livetv", ImageTags: {} },
];

// ---- live TV ----------------------------------------------------------------------------
const CHANNELS = [
  ["TSN 1", "sports"], ["TSN 2", "sports"], ["TSN 3", "sports"], ["TSN 4", "sports"], ["TSN 5", "sports"], ["SPORTSNET EAST", "sports"], ["SPORTSNET WEST", "sports"],
  ["SPORTSNET PACIFIC HD", "sports"], ["CA EN: SPORTSNET ONTARIO HD", "sports"], ["SPORTSNET 360", "sports"], ["CA EN: ROGERS SPORTSNET ONE HD", "sports"], ["TVA SPORTS", "sports"],
  ["RDS", "sports"], ["CBC", "news"], ["CBC NEWS NETWORK", "news"], ["CTV NEWS", "news"], ["CARTOON NETWORK", "kids"], ["TREEHOUSE", "kids"], ["MOVIE CHANNEL", "movies"],
  ["CINEMA ONE", "movies"], ["DRAMA HD", "series"], ["COMEDY HD", "series"], ["DOC CHANNEL", "other"], ["WEATHER", "other"],
].map(([name, kind], n) => ({ Id: id("c", n), Name: name, kind, number: String(n + 1) }));
const SHOW_TITLES = { sports: ["Live: NHL Hockey", "Live: NFL Football", "Live: NBA Basketball", "Hockey Central", "SportsCentre"], news: ["The National", "News Now", "World Report"], kids: ["Cartoon Hour", "Story Time"], movies: ["Movie of the Day", "Late Feature"], series: ["Prime Drama", "Sitcom Block"], other: ["Nature Walk", "Weather Now"] };

function programsFor(channel, from, to) {
  const out = [];
  const titles = SHOW_TITLES[channel.kind];
  const slot = (45 + (hash(channel.Name) % 4) * 15) * 60_000;
  let start = Math.floor((from - 6 * 3_600_000) / slot) * slot + (hash(channel.Name) % 9) * 60_000;
  for (let n = 0; start < to; n++) {
    const title = titles[(hash(channel.Name) + Math.floor(start / slot)) % titles.length];
    const live = channel.kind === "sports" && title.startsWith("Live");
    out.push({
      Id: `p${channel.Id.slice(0, 6)}${start}`, ChannelId: channel.Id, Name: title, EpisodeTitle: live ? "Toronto Maple Leafs at Edmonton Oilers" : undefined,
      Overview: live ? "Regular season game. Pre-game coverage begins at the top of the hour." : lorem, StartDate: new Date(start).toISOString(), EndDate: new Date(start + slot).toISOString(),
      IsSports: channel.kind === "sports", IsNews: channel.kind === "news", IsKids: channel.kind === "kids", IsMovie: channel.kind === "movies", IsSeries: channel.kind === "series",
      ImageTags: {}, Type: "Program",
    });
    start += slot;
  }
  return out;
}
const channelItem = (channel) => ({
  Id: channel.Id, Name: channel.Name, Type: "TvChannel", ChannelNumber: channel.number, MediaType: "Video", ImageTags: {},
  CurrentProgram: programsFor(channel, Date.now(), Date.now() + 1).find((p) => Date.parse(p.StartDate) <= Date.now() && Date.parse(p.EndDate) > Date.now()),
});

// ---- helpers ----------------------------------------------------------------------------
const send = (res, status, body, headers = {}) => {
  const text = body === undefined ? "" : typeof body === "string" ? body : JSON.stringify(body);
  res.writeHead(status, { "Content-Type": typeof body === "string" ? "text/plain" : "application/json", ...headers });
  res.end(text);
};
const list = (items, start = 0) => ({ Items: items, TotalRecordCount: items.length, StartIndex: start });

function png(width, height, hue, seed) {
  const rows = [];
  for (let y = 0; y < height; y++) {
    const row = Buffer.alloc(1 + width * 3);
    for (let x = 0; x < width; x++) {
      const t = (x / width + y / height) / 2;
      const h = (hue + t * 50) % 360;
      const c = (1 - Math.abs(2 * 0.35 - 1)) * 0.6;
      const k = (n) => (n + h / 60) % 6;
      const f = (n) => 0.35 - c / 2 + (c / 2) * Math.max(-1, Math.min(k(n) - 3, Math.min(9 - k(n), 1))) + 0.15 * (1 - t);
      row[1 + x * 3] = Math.round(255 * f(0));
      row[2 + x * 3] = Math.round(255 * f(8));
      row[3 + x * 3] = Math.round(255 * f(4));
    }
    rows.push(row);
  }
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data]);
    const head = Buffer.alloc(4); head.writeUInt32BE(data.length);
    const crc = Buffer.alloc(4); crc.writeUInt32BE(zlib.crc32(body) >>> 0);
    return Buffer.concat([head, body, crc]);
  };
  const header = Buffer.alloc(13); header.writeUInt32BE(width, 0); header.writeUInt32BE(height, 4); header[8] = 8; header[9] = 2;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", header), chunk("IDAT", zlib.deflateSync(Buffer.concat(rows))), chunk("IEND", Buffer.alloc(0))]);
}

function query(url, item, params) {
  let items = library.filter((entry) => entry.Type !== "Season" && entry.Type !== "Episode");
  const types = (params.get("IncludeItemTypes") || "").split(",").filter(Boolean);
  if (types.length) items = library.filter((entry) => types.includes(entry.Type));
  const parent = params.get("ParentId");
  if (parent === MOVIES_LIB) items = movies;
  else if (parent === SHOWS_LIB) items = shows;
  else if (parent && byId.get(parent)?.Type === "Series") items = library.filter((entry) => entry.SeriesId === parent);
  const filters = (params.get("Filters") || "").split(",");
  if (filters.includes("IsUnplayed")) items = items.filter((entry) => !entry.UserData?.Played);
  if (filters.includes("IsPlayed")) items = items.filter((entry) => entry.UserData?.Played);
  if (filters.includes("IsFavorite")) items = items.filter((entry) => entry.UserData?.IsFavorite);
  const term = params.get("SearchTerm")?.toLowerCase();
  if (term) items = items.filter((entry) => entry.Name.toLowerCase().includes(term));
  const genre = params.get("Genres");
  if (genre) items = items.filter((entry) => entry.Genres?.includes(genre));
  const min = Number(params.get("MinCommunityRating") || 0);
  if (min) items = items.filter((entry) => (entry.CommunityRating || 0) >= min);
  const ids = params.get("Ids");
  if (ids) items = ids.split(",").map((one) => byId.get(one)).filter(Boolean);
  const sort = (params.get("SortBy") || "SortName").split(",")[0];
  if (sort === "Random") items = [...items].sort(() => Math.random() - 0.5);
  else if (sort === "CommunityRating") items = [...items].sort((a, b) => (b.CommunityRating || 0) - (a.CommunityRating || 0));
  else if (sort === "PremiereDate" || sort === "ProductionYear") items = [...items].sort((a, b) => (b.ProductionYear || 0) - (a.ProductionYear || 0));
  else items = [...items].sort((a, b) => a.Name.localeCompare(b.Name));
  if (params.get("SortOrder") === "Ascending" && sort !== "SortName") items.reverse();
  const start = Number(params.get("StartIndex") || 0);
  const limit = Number(params.get("Limit") || 60);
  return { Items: items.slice(start, start + limit), TotalRecordCount: items.length, StartIndex: start };
}

const directPlayable = (item) => item.Type === "Movie" && Number(item.Id.slice(1, 4)) % 2 === 0;

function mediaSource(item) {
  const live = item.Type === "TvChannel";
  if (directPlayable(item)) {
    return {
      Id: `src${item.Id.slice(0, 8)}`, Name: item.Name, Container: "mp4", Protocol: "File", SupportsDirectPlay: true, SupportsDirectStream: true, SupportsTranscoding: true,
      RunTimeTicks: 45 * TICKS, Bitrate: 1_500_000, DefaultAudioStreamIndex: 1,
      MediaStreams: [
        { Type: "Video", Index: 0, Codec: "h264", Width: 854, Height: 480, DisplayTitle: "480p H264", IsDefault: true },
        { Type: "Audio", Index: 1, Codec: "aac", Channels: 2, Language: "eng", DisplayTitle: "English AAC Stereo", IsDefault: true },
      ],
    };
  }
  const video = { Type: "Video", Index: 0, Codec: "h264", Width: 1280, Height: 720, BitRate: 4_000_000, DisplayTitle: "720p H264", IsDefault: true };
  const audio = { Type: "Audio", Index: 1, Codec: "aac", Channels: 2, Language: "eng", DisplayTitle: "English AAC Stereo", IsDefault: true };
  const subs = live ? [] : [{ Type: "Subtitle", Index: 2, Codec: "subrip", Language: "eng", DisplayTitle: "English SUBRIP", IsTextSubtitleStream: true, IsExternal: false, DeliveryMethod: "External", DeliveryUrl: `/Videos/${item.Id}/mock/Subtitles/2/0/Stream.vtt` }];
  return {
    Id: `src${item.Id.slice(0, 8)}`, Name: item.Name, Container: "ts", Protocol: "Http", SupportsDirectPlay: false, SupportsDirectStream: false, SupportsTranscoding: true,
    RunTimeTicks: live ? undefined : (item.RunTimeTicks ?? 180 * TICKS), IsInfiniteStream: live, LiveStreamId: live ? `live-${item.Id}` : undefined,
    TranscodingUrl: `/videos/${item.Id}/main.m3u8?mock=1`, TranscodingSubProtocol: "hls", MediaStreams: [video, audio, ...subs], Bitrate: 4_000_000,
  };
}

// ---- routes -----------------------------------------------------------------------------
const quick = { started: 0 };
const server = http.createServer(async (req, res) => {
  // Browser clients (the TV app's dev build) call from another origin, as with a real server.
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Headers", "*");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS");
  if (req.method === "OPTIONS") {
    res.writeHead(204);
    res.end();
    return;
  }
  const url = new URL(req.url, `http://${req.headers.host}`);
  const path = decodeURIComponent(url.pathname);
  const p = url.searchParams;
  const body = await new Promise((resolve) => {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => {
      try { resolve(chunks.length ? JSON.parse(Buffer.concat(chunks).toString()) : {}); } catch { resolve({}); }
    });
  });
  console.log(req.method, req.url.slice(0, 110));
  let m;
  try {
    if (path === "/System/Info/Public") return send(res, 200, { ServerName: "Mock Jellyfin", Id: "mock", Version: "10.10.0", LocalAddress: `http://localhost:${PORT}` });
    if (path === "/Users/Public") return send(res, 200, [{ Id: USER.Id, Name: USER.Name }]);
    if (path === "/Users/AuthenticateByName") {
      if (body.Pw && body.Pw !== "demo") return send(res, 401, "bad password");
      return send(res, 200, { AccessToken: "mock-token", User: { ...USER, Name: body.Username || USER.Name, Policy: { IsAdministrator: true } } });
    }
    if (path === "/QuickConnect/Enabled") return send(res, 200, true);
    if (path === "/QuickConnect/Initiate") { quick.started = Date.now(); return send(res, 200, { Secret: "secret", Code: "246810" }); }
    if (path === "/QuickConnect/Connect") return send(res, 200, { Authenticated: Date.now() - quick.started > 6000 });
    if (path === "/Users/AuthenticateWithQuickConnect") return send(res, 200, { AccessToken: "mock-token", User: { ...USER, Policy: { IsAdministrator: true } } });
    if (path === "/Users/Me") return send(res, 200, { ...USER, Policy: { IsAdministrator: true } });
    if (/^\/Users\/[^/]+\/Views$/.test(path)) return send(res, 200, list(views));
    if (/^\/Users\/[^/]+\/Items\/Resume$/.test(path)) return send(res, 200, list([...movies.filter((x) => x.UserData.PlaybackPositionTicks), episodes.find((x) => x.UserData.PlaybackPositionTicks)]));
    if (path === "/Shows/NextUp") return send(res, 200, list(episodes.filter((x) => x.IndexNumber === 3 && x.ParentIndexNumber === 1).slice(0, 6)));
    if (path === "/Shows/Upcoming") return send(res, 200, list([]));
    if (/^\/Users\/[^/]+\/Items\/Latest$/.test(path)) { const t = p.get("IncludeItemTypes"); return send(res, 200, (t === "Series" ? shows : movies).slice(0, 18)); }
    if ((m = path.match(/^\/Users\/[^/]+\/Items\/([^/]+)$/)) && m[1] !== "Latest" && m[1] !== "Resume") {
      const channel = CHANNELS.find((x) => x.Id === m[1]);
      const found = byId.get(m[1]) || views.find((x) => x.Id === m[1]) || (channel && channelItem(channel));
      if (!found) return send(res, 404, "not found");
      return send(res, 200, { ...found, MediaSources: found.MediaType === "Video" ? [mediaSource(found)] : undefined });
    }
    if (/^\/Users\/[^/]+\/Items$/.test(path)) return send(res, 200, query(url, null, p));
    if (path === "/Genres") return send(res, 200, list(GENRES.map((name, n) => ({ Id: id("g", n), Name: name, Type: "Genre", ImageTags: {} }))));
    if (path === "/Items/Filters") return send(res, 200, { Genres: GENRES, Years: [2020, 2010, 2000], OfficialRatings: ["G", "PG", "R"], Tags: [] });
    if ((m = path.match(/^\/Items\/([^/]+)\/Similar$/))) return send(res, 200, list(movies.slice(4, 14)));
    if ((m = path.match(/^\/Shows\/([^/]+)\/Seasons$/))) return send(res, 200, list(seasons.filter((x) => x.SeriesId === m[1])));
    if ((m = path.match(/^\/Shows\/([^/]+)\/Episodes$/))) {
      const season = p.get("SeasonId");
      return send(res, 200, list(episodes.filter((x) => x.SeriesId === m[1] && (!season || x.SeasonId === season))));
    }
    if ((m = path.match(/^\/Items\/([^/]+)\/(LocalTrailers|SpecialFeatures|Ancestors)$/))) return send(res, 200, []);
    if ((m = path.match(/^\/Items\/([^/]+)\/ThemeSongs$/))) return send(res, 200, list([]));
    if ((m = path.match(/^\/MediaSegments\/([^/]+)$/))) return send(res, 200, list([]));
    if (path === "/LiveTv/Channels") return send(res, 200, list(CHANNELS.map(channelItem)));
    if (path === "/LiveTv/Programs") {
      const from = Date.parse(body.MinEndDate || new Date().toISOString());
      const to = Date.parse(body.MaxStartDate || new Date(Date.now() + 6 * 3_600_000).toISOString());
      const wanted = new Set(body.ChannelIds || []);
      return send(res, 200, list(CHANNELS.filter((c) => wanted.has(c.Id)).flatMap((c) => programsFor(c, from, to))));
    }
    if ((m = path.match(/^\/Items\/([^/]+)\/PlaybackInfo$/))) {
      const found = byId.get(m[1]) || CHANNELS.map(channelItem).find((c) => c.Id === m[1]);
      if (!found) return send(res, 404, "not found");
      return send(res, 200, { PlaySessionId: `play-${Date.now()}`, MediaSources: [mediaSource(found)] });
    }
    if ((m = path.match(/^\/videos\/([^/]+)\/main\.m3u8$/)) || (m = path.match(/^\/videos\/([^/]+)\/(seg\d+\.ts)$/))) {
      const file = path.endsWith(".m3u8") ? "main.m3u8" : m[2];
      const full = join(cache, file);
      if (!existsSync(full)) return send(res, 404, "missing");
      let data = readFileSync(full);
      if (file === "main.m3u8") data = Buffer.from(data.toString().replace(/^(seg\d+\.ts)$/gm, `/videos/${m[1]}/$1`));
      res.writeHead(200, { "Content-Type": file.endsWith(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp2t", "Content-Length": data.length });
      return res.end(data);
    }
    if ((m = path.match(/^\/Videos\/([^/]+)\/stream(\.\w+)?$/))) {
      const full = join(cache, "movie.mp4");
      const size = statSync(full).size;
      const range = /bytes=(\d*)-(\d*)/.exec(req.headers.range || "");
      if (range) {
        const startAt = range[1] ? Number(range[1]) : 0;
        const endAt = range[2] ? Math.min(Number(range[2]), size - 1) : size - 1;
        res.writeHead(206, { "Content-Type": "video/mp4", "Accept-Ranges": "bytes", "Content-Range": `bytes ${startAt}-${endAt}/${size}`, "Content-Length": endAt - startAt + 1 });
        return createReadStream(full, { start: startAt, end: endAt }).pipe(res);
      }
      res.writeHead(200, { "Content-Type": "video/mp4", "Accept-Ranges": "bytes", "Content-Length": size });
      return createReadStream(full).pipe(res);
    }
    if ((m = path.match(/^\/Videos\/[^/]+\/[^/]+\/Subtitles\/\d+\/0\/Stream\.vtt$/))) {
      res.writeHead(200, { "Content-Type": "text/vtt" });
      return res.end("WEBVTT\n\n00:00:01.000 --> 00:00:08.000\nThis is the mock subtitle track.\n\n00:00:10.000 --> 00:00:20.000\nSubtitles are working.\n");
    }
    if ((m = path.match(/^\/Items\/([^/]+)\/Images\/(\w+)(?:\/\d+)?$/))) {
      const wide = m[2] !== "Primary";
      const data = png(wide ? 480 : 240, wide ? 270 : 360, hash(m[1]) % 360, 0);
      res.writeHead(200, { "Content-Type": "image/png", "Content-Length": data.length, "Cache-Control": "max-age=3600" });
      return res.end(data);
    }
    if (path.startsWith("/Users/") && path.includes("/Images/")) return send(res, 404, "none");
    if (path === "/Sessions") {
      return send(res, 200, [
        { Id: "s1", DeviceId: "tv1", DeviceName: "Living Room TV", Client: "Finplay", UserId: USER.Id, UserName: "demo", SupportsRemoteControl: true },
        { Id: "s2", DeviceId: "tv2", DeviceName: "Someone Else's TV", Client: "Jellyfin Android TV", UserId: "99999999999999999999999999999999", UserName: "other", SupportsRemoteControl: true },
        { Id: "s3", DeviceId: "tv3", DeviceName: "Bedroom TV", Client: "Jellyfin for Tizen", UserId: USER.Id, UserName: "demo", SupportsRemoteControl: false },
      ]);
    }
    if (path === "/debug/push") {
      for (const socket of sockets) sendFrame(socket, JSON.stringify(body));
      return send(res, 200, { sent: sockets.size });
    }
    if (path === "/SyncPlay/List") return send(res, 200, [{ GroupId: "g1", GroupName: "Movie night", State: "Idle", Participants: ["alex"] }]);
    if (req.method === "POST" && path.startsWith("/SyncPlay/")) {
      console.log("SYNCPLAY", path, JSON.stringify(body));
      const action = path.split("/").pop();
      if (action === "New" || action === "Join") {
        const data = { GroupId: "g1", GroupName: body.GroupName || "Movie night", State: "Idle", Participants: ["demo"] };
        for (const socket of sockets) sendFrame(socket, JSON.stringify({ MessageType: "SyncPlayGroupUpdate", Data: { Type: "GroupJoined", GroupId: "g1", Data: data } }));
      }
      return send(res, 204);
    }
    if (req.method === "POST" && path.startsWith("/Sessions/")) return send(res, 204);
    if (req.method === "POST" && (path.startsWith("/LiveStreams/") || path.startsWith("/UserFavoriteItems") || path.startsWith("/UserPlayedItems"))) {
      const target = byId.get(path.split("/").pop());
      if (path.startsWith("/UserFavoriteItems") && target) target.UserData.IsFavorite = true;
      return send(res, 200, {});
    }
    if (req.method === "DELETE") return send(res, 204);
    if (path.startsWith("/Playlists") || /\/Items.*Playlist/.test(path)) return send(res, 200, list([]));
    return send(res, 404, `mock: no route for ${path}`);
  } catch (err) {
    console.error(err);
    return send(res, 500, String(err));
  }
});
const sockets = new Set();

function sendFrame(socket, text) {
  const payload = Buffer.from(text);
  let header;
  if (payload.length < 126) header = Buffer.from([0x81, payload.length]);
  else { header = Buffer.alloc(4); header[0] = 0x81; header[1] = 126; header.writeUInt16BE(payload.length, 2); }
  socket.write(Buffer.concat([header, payload]));
}

server.on("upgrade", (req, socket) => {
  const key = req.headers["sec-websocket-key"];
  if (!key || !req.url.startsWith("/socket")) return socket.destroy();
  const accept = crypto.createHash("sha1").update(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
  socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
  sockets.add(socket);
  console.log("WS open");
  sendFrame(socket, JSON.stringify({ MessageType: "ForceKeepAlive", Data: 60 }));
  socket.on("data", (buffer) => {
    // Client frames are masked; read just enough to log what the app sends.
    if ((buffer[0] & 0x0f) === 8) { socket.end(); return; }
    let length = buffer[1] & 0x7f, offset = 2;
    if (length === 126) { length = buffer.readUInt16BE(2); offset = 4; }
    const mask = buffer.subarray(offset, offset + 4);
    const data = Buffer.from(buffer.subarray(offset + 4, offset + 4 + length)).map((byte, i) => byte ^ mask[i % 4]);
    console.log("WS message", data.toString().slice(0, 120));
  });
  socket.on("close", () => sockets.delete(socket));
  socket.on("error", () => sockets.delete(socket));
});

server.listen(PORT, () => console.log(`Mock Jellyfin on http://localhost:${PORT}`));
