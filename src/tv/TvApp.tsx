import { useEffect, useRef, useState } from "react";
import { HashRouter, Navigate, NavLink, Outlet, Route, Routes, useLocation, useNavigate } from "react-router-dom";
import { SessionProvider, useSession } from "../session";
import { PlaybackProvider, usePlayback } from "../playback";
import { SyncPlayProvider } from "../syncplay";
import { RemoteProvider } from "../remote";
import { DownloadsProvider } from "../downloads";
import { exitApp } from "../tv";
import { Mark } from "../icons";
import { userImageUrl } from "../media";
import { focusElement, focusInitial } from "./nav";
import { Home } from "./pages/Home";
import { Library } from "./pages/Library";
import { Detail } from "./pages/Detail";
import { Person } from "./pages/Person";
import { LiveTv } from "./pages/LiveTv";
import { Search } from "./pages/Search";
import { Diagnostics, Settings } from "./pages/Settings";
import { Login } from "./pages/Login";
import { Player } from "./pages/Player";
import { diag } from "./diag";

function Splash() {
  return (
    <div className="splash">
      <Mark size={96} />
    </div>
  );
}

function RequireAuth() {
  const { status } = useSession();
  if (status === "loading") return <Splash />;
  if (status !== "ready" && status !== "offline") return <Navigate to="/login" replace />;
  return <Outlet />;
}

const ICONS: Record<string, string> = {
  search: "M10.5 3a7.5 7.5 0 0 1 5.96 12.05l4.25 4.24-1.42 1.42-4.24-4.25A7.5 7.5 0 1 1 10.5 3Zm0 2a5.5 5.5 0 1 0 0 11 5.5 5.5 0 0 0 0-11Z",
  home: "M12 3 2.5 11h2.5v9h5.5v-6h3v6H19v-9h2.5L12 3Z",
  movies: "M4 4h16v16H4V4Zm2 2v2h2V6H6Zm10 0v2h2V6h-2ZM6 10v4h12v-4H6Zm0 6v2h2v-2H6Zm10 0v2h2v-2h-2Z",
  shows: "M3 6h18v12H3V6Zm2 2v8h14V8H5Zm3-6 4 3 4-3 1 1.2L13.5 6h-3L7 3.2 8 2Z",
  live: "M3 7h18v12H3V7Zm2 2v8h14V9H5Zm4-6 3 3 3-3 1.2 1.2L13.5 6h-3L7.8 4.2 9 3Zm.5 8.2 5 2.8-5 2.8v-5.6Z",
  library: "M4 5h4v14H4V5Zm6 0h4v14h-4V5Zm6.4.6 3.8-1.3 4.5 13.2-3.8 1.3-4.5-13.2Z",
  settings: "M12 8.5a3.5 3.5 0 1 1 0 7 3.5 3.5 0 0 1 0-7Zm-1.4-6h2.8l.5 2.6 1.9.8 2.2-1.5 2 2-1.5 2.2.8 1.9 2.6.5v2.8l-2.6.5-.8 1.9 1.5 2.2-2 2-2.2-1.5-1.9.8-.5 2.6h-2.8l-.5-2.6-1.9-.8-2.2 1.5-2-2 1.5-2.2-.8-1.9-2.6-.5v-2.8l2.6-.5.8-1.9L4.7 6.4l2-2 2.2 1.5 1.9-.8.5-2.6Z",
};

function Icon({ name }: { name: string }) {
  return (
    <svg viewBox="0 0 24 24" width="1em" height="1em" aria-hidden="true">
      <path d={ICONS[name] ?? ICONS.library} fill="currentColor" fillRule="evenodd" />
    </svg>
  );
}

/** The menu down the left: icons only, names showing while it has focus. */
function Rail() {
  const { views, client, imageTag, username } = useSession();
  const libraries = views.filter((view) => ["movies", "tvshows", "homevideos", "musicvideos", "boxsets", undefined].includes(view.CollectionType ?? undefined) && view.CollectionType !== "livetv");
  const hasLive = views.some((view) => view.CollectionType === "livetv");
  const avatar = client ? userImageUrl(client.auth, imageTag) : undefined;
  const iconOf = (type?: string) => (type === "movies" ? "movies" : type === "tvshows" ? "shows" : "library");
  return (
    <nav className="rail" data-rail aria-label="Menu">
      <div className="rail-brand">
        <Mark size={40} />
      </div>
      <NavLink to="/search" className="rail-item">
        <Icon name="search" />
        <span>Search</span>
      </NavLink>
      <NavLink to="/" end className="rail-item" data-rail-home>
        <Icon name="home" />
        <span>Home</span>
      </NavLink>
      {hasLive ? (
        <NavLink to="/livetv" className="rail-item">
          <Icon name="live" />
          <span>Live TV</span>
        </NavLink>
      ) : null}
      {libraries.map((view) => (
        <NavLink key={view.Id} to={`/library/${view.Id}`} className="rail-item">
          <Icon name={iconOf(view.CollectionType ?? undefined)} />
          <span>{view.Name}</span>
        </NavLink>
      ))}
      <div className="rail-spacer" />
      <NavLink to="/settings" className="rail-item">
        {avatar ? <img className="rail-avatar" src={avatar} alt="" /> : <Icon name="settings" />}
        <span>{username || "Settings"}</span>
      </NavLink>
    </nav>
  );
}

function Shell() {
  const location = useLocation();
  const playing = location.pathname.startsWith("/playing");
  return (
    <div className={`tv-root${playing ? " is-playing" : ""}`}>
      {playing ? null : <Rail />}
      <main className="tv-main" data-main data-scroll key={playing ? "player" : location.pathname}>
        <Outlet />
      </main>
    </div>
  );
}

/** Back goes back a page; on Home it moves to the menu, then asks once before leaving the app. */
function BackKey() {
  const navigate = useNavigate();
  const location = useLocation();
  const { busy, stop } = usePlayback();
  const [note, setNote] = useState("");
  const armed = useRef(0);
  const timer = useRef(0);
  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      const key = event.key;
      const input = event.target instanceof HTMLInputElement;
      if (!(key === "GoBack" || key === "Escape" || key === "BrowserBack" || (key === "Backspace" && !input))) return;
      if (event.defaultPrevented) return;
      event.preventDefault();
      // The resume question from the playback provider.
      const resume = document.querySelector<HTMLElement>(".sheet-backdrop");
      if (resume) {
        resume.click();
        return;
      }
      // "Tuning…" or "Starting…": Back calls it off and stays put.
      if (busy && !location.pathname.startsWith("/playing")) {
        void stop();
        return;
      }
      if (input) {
        (event.target as HTMLInputElement).blur();
        focusInitial();
        return;
      }
      const inRail = document.activeElement?.closest("[data-rail]");
      if (location.pathname !== "/" && location.pathname !== "/login") {
        if (window.history.length > 1 && location.key !== "default") navigate(-1);
        else navigate("/", { replace: true });
        return;
      }
      if (!inRail && location.pathname === "/") {
        focusElement(document.querySelector<HTMLElement>("[data-rail-home]"));
        return;
      }
      if (performance.now() < armed.current) {
        exitApp();
        return;
      }
      armed.current = performance.now() + 2500;
      setNote("Press Back again to exit Finplay");
      window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setNote(""), 2500);
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [location, navigate, busy, stop]);
  return note ? <div className="toast">{note}</div> : null;
}

/** What starts playing and every error, for Settings → Diagnostics. */
function PlaybackLog() {
  const { active, error, busy } = usePlayback();
  const location = useLocation();
  useEffect(() => {
    if (!active) return diag("playback", "stopped");
    diag("playback", { type: active.item.Type, name: active.item.Name, method: active.method, badge: active.badge, video: active.videoCodec, audio: active.audioCodec, height: active.height, live: Boolean(active.liveStreamId) });
  }, [active]);
  useEffect(() => {
    if (error) diag("playback-error", error);
  }, [error]);
  useEffect(() => diag("busy", String(busy)), [busy]);
  useEffect(() => diag("route", location.pathname), [location.pathname]);
  return null;
}

/** From pressing play until the picture is up: a calm spinner in the middle of the screen. */
function Starting() {
  const { busy, active } = usePlayback();
  const location = useLocation();
  // The player draws its own once it's open.
  if (!busy || location.pathname.startsWith("/playing")) return null;
  return (
    <div className="starting" role="status">
      <span className="spinner" />
      <span>{active?.item.Type === "TvChannel" ? "Tuning…" : "Starting…"}</span>
    </div>
  );
}

/** Playback errors from anywhere, including streams started from another device. */
function PlaybackError() {
  const { error, clearError } = usePlayback();
  useEffect(() => {
    if (!error || /Trying again/.test(error)) return;
    const timer = window.setTimeout(clearError, 7000);
    return () => window.clearTimeout(timer);
  }, [error, clearError]);
  return error ? <div className="toast toast-error" role="alert">{error}</div> : null;
}

export function TvApp() {
  return (
    <HashRouter>
      <SessionProvider>
        <DownloadsProvider>
          <PlaybackProvider>
            <SyncPlayProvider>
              <RemoteProvider>
                <Routes>
                  <Route path="/login" element={<Login />} />
                  <Route element={<RequireAuth />}>
                    <Route element={<Shell />}>
                      <Route path="/" element={<Home />} />
                      <Route path="/library/:id" element={<Library />} />
                      <Route path="/item/:id" element={<Detail />} />
                      <Route path="/person/:id" element={<Person />} />
                      <Route path="/livetv" element={<LiveTv />} />
                      <Route path="/search" element={<Search />} />
                      <Route path="/settings" element={<Settings />} />
                      <Route path="/diagnostics" element={<Diagnostics />} />
                      <Route path="/playing/:id" element={<Player />} />
                    </Route>
                  </Route>
                  <Route path="*" element={<Navigate to="/" replace />} />
                </Routes>
                <BackKey />
                <Starting />
                <PlaybackError />
                <PlaybackLog />
              </RemoteProvider>
            </SyncPlayProvider>
          </PlaybackProvider>
        </DownloadsProvider>
      </SessionProvider>
    </HashRouter>
  );
}
