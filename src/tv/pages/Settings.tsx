import { useState } from "react";
import { useSession } from "../../session";
import { loadSettings, QUALITY_RATES, saveSettings } from "../../settings";
import { VERSION } from "../../jellyfin";
import { avplay, setTvEngine, setTvLiveMode, tvEngine, tvLiveMode } from "../../avplay";
import { setCrashReporting } from "../../crash";
import type { Settings as Prefs } from "../../types";
import { usePageFocus } from "../ui";
import { useNavigate } from "react-router-dom";
import { diagEntries } from "../diag";
import { androidShell } from "../../tv";

type Option<T> = { value: T; label: string };

function Choice<T>({ label, hint, value, options, onPick }: { label: string; hint?: string; value: T; options: Option<T>[]; onPick: (value: T) => void }) {
  return (
    <div className="setting" data-row>
      <div className="setting-text">
        <strong>{label}</strong>
        {hint ? <span>{hint}</span> : null}
      </div>
      <div className="chips">
        {options.map((option) => (
          <button key={String(option.value)} className={`chip${option.value === value ? " on" : ""}`} onClick={() => onPick(option.value)}>
            {option.label}
          </button>
        ))}
      </div>
    </div>
  );
}

const ON_OFF: Option<boolean>[] = [
  { value: true, label: "On" },
  { value: false, label: "Off" },
];

export function Settings() {
  const { username, server, logout, addAccount, accounts } = useSession();
  const [prefs, setPrefs] = useState(loadSettings);
  const android = androidShell();
  const [engine, setEngine] = useState(tvEngine);
  const [liveMode, setLiveMode] = useState(tvLiveMode);
  const navigate = useNavigate();
  usePageFocus(true);

  const change = <K extends keyof Prefs>(key: K, value: Prefs[K]) => {
    const next = { ...prefs, [key]: value };
    setPrefs(next);
    saveSettings(next);
    if (key === "crashReports") setCrashReporting(value as boolean);
  };

  return (
    <div className="page settings">
      <header className="page-head">
        <h1>Settings</h1>
      </header>
      <section className="setting-group">
        <h2>Account</h2>
        <div className="setting" data-row>
          <div className="setting-text">
            <strong>{username}</strong>
            <span>{server.replace(/^https?:\/\//, "")}</span>
          </div>
          <div className="chips">
            <button className="chip" data-autofocus onClick={addAccount}>
              {accounts.length > 1 ? "Switch profile" : "Add profile"}
            </button>
            <button className="chip" onClick={logout}>
              Sign out
            </button>
          </div>
        </div>
      </section>
      <section className="setting-group">
        <h2>Playback</h2>
        {/* Only Samsung TVs have a second player to pick. */}
        {avplay() ? (
          <Choice
            label="Video player"
            hint="Samsung's player handles live TV, 4K, HEVC and surround best. Switch only if a stream won't play."
            value={engine}
            options={[
              { value: "native" as const, label: "Samsung (recommended)" },
              { value: "browser" as const, label: "Browser" },
            ]}
            onPick={(value) => {
              setTvEngine(value);
              setEngine(value);
            }}
          />
        ) : null}
        <Choice
          label="Live TV"
          hint="Through Jellyfin repackages channels so a stream that stalls or repeats doesn't loop or lose its sound. Direct passes the channel through untouched."
          value={liveMode}
          options={[
            { value: "server" as const, label: "Through Jellyfin (steadier)" },
            { value: "direct" as const, label: "Direct" },
          ]}
          onPick={(value) => {
            setTvLiveMode(value);
            setLiveMode(value);
          }}
        />
        <Choice
          label="Streaming quality"
          hint="Original plays files as they are. Lower it if your Wi-Fi can't keep up."
          value={prefs.maxBitrate}
          options={QUALITY_RATES.map((rate) => ({ value: rate.value, label: rate.label }))}
          onPick={(value) => change("maxBitrate", value)}
        />
        <Choice label="Subtitles" value={prefs.subtitlesEnabled} options={ON_OFF} onPick={(value) => change("subtitlesEnabled", value)} />
        <Choice
          label="Subtitle size"
          value={prefs.subtitleScale}
          options={[
            { value: 0.8, label: "Small" },
            { value: 1, label: "Medium" },
            { value: 1.3, label: "Large" },
          ]}
          onPick={(value) => change("subtitleScale", value)}
        />
        <Choice label="Skip intros automatically" value={prefs.autoSkipIntro} options={ON_OFF} onPick={(value) => change("autoSkipIntro", value)} />
        <Choice label="Play the next episode" value={prefs.autoplayNext} options={ON_OFF} onPick={(value) => change("autoplayNext", value)} />
        <Choice
          label="Trailer previews"
          hint="Plays a title's trailer behind it when you stop on it for a moment."
          value={prefs.trailerPreviews}
          options={[
            { value: "muted" as const, label: "Muted" },
            { value: "sound" as const, label: "With sound" },
            { value: "off" as const, label: "Off" },
          ]}
          onPick={(value) => change("trailerPreviews", value)}
        />
      </section>
      <section className="setting-group">
        <h2>About</h2>
        <Choice label="Send crash reports" hint="Helps fix what goes wrong on TVs. No account details are sent." value={prefs.crashReports} options={ON_OFF} onPick={(value) => change("crashReports", value)} />
        <div className="setting" data-row>
          <div className="setting-text">
            <strong>Diagnostics</strong>
            <span>What the player and images did recently.</span>
          </div>
          <div className="chips">
            <button className="chip" onClick={() => navigate("/diagnostics")}>
              Open
            </button>
          </div>
        </div>
        {android ? (
          <div className="setting" data-row>
            <div className="setting-text">
              <strong>Updates</strong>
              <span>Finplay checks for a new version each time it opens.</span>
            </div>
            <div className="chips">
              <button className="chip" onClick={() => android.checkForUpdate()}>
                Check now
              </button>
            </div>
          </div>
        ) : null}
        <p className="muted">
          Finplay for {android ? "Fire TV" : "Samsung TV"} {VERSION}
        </p>
      </section>
    </div>
  );
}

/** The recent diagnostics, newest first, scrolled with the remote. */
export function Diagnostics() {
  const [entries] = useState(() => diagEntries().reverse());
  usePageFocus(true);
  return (
    <div className="page diagnostics">
      <header className="page-head">
        <h1>Diagnostics</h1>
      </header>
      <div className="diag-list">
        {entries.map((entry, index) => (
          <button key={index} className="diag-row" data-autofocus={index === 0 || undefined}>
            <span>{entry.at}</span>
            <strong>{entry.kind}</strong>
            <code>{entry.detail}</code>
          </button>
        ))}
      </div>
    </div>
  );
}
