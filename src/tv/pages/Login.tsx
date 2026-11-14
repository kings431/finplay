import { useEffect, useRef, useState, type FormEvent } from "react";
import { Navigate } from "react-router-dom";
import { useSession } from "../../session";
import { Jellyfin, normalizeServer } from "../../jellyfin";
import { Wordmark } from "../../icons";
import { focusInitial } from "../nav";

/** Sign in with a code approved on a phone or computer (no typing with the remote), or a password. */
export function Login() {
  const { status, login, adopt, deviceFor, accounts, switchTo } = useSession();
  const [server, setServer] = useState(() => localStorage.getItem("finplay.server") || "http://");
  const [mode, setMode] = useState<"profiles" | "quick" | "password">(accounts.length ? "profiles" : "quick");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const poll = useRef(0);

  useEffect(() => () => window.clearTimeout(poll.current), []);
  useEffect(() => {
    requestAnimationFrame(() => focusInitial());
  }, [mode]);

  if (status === "ready" || status === "offline") return <Navigate to="/" replace />;

  const ready = /^https?:\/\/[^/\s]+/i.test(server.trim());

  async function quickConnect() {
    window.clearTimeout(poll.current);
    setError("");
    setCode("");
    setBusy(true);
    try {
      const address = normalizeServer(server);
      const device = deviceFor(address);
      const started = await Jellyfin.quickConnectStart(address, device);
      localStorage.setItem("finplay.server", address);
      setCode(started.Code);
      const deadline = Date.now() + 10 * 60_000;
      const check = async () => {
        try {
          if (await Jellyfin.quickConnectReady(address, device, started.Secret)) {
            adopt(address, await Jellyfin.quickConnectLogin(address, device, started.Secret), device);
            return;
          }
          if (Date.now() > deadline) throw new Error("That code expired. Get a new one.");
          poll.current = window.setTimeout(() => void check(), 2500);
        } catch (err) {
          setCode("");
          setError(err instanceof Error ? err.message : "Quick Connect failed.");
        }
      };
      poll.current = window.setTimeout(() => void check(), 2500);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Quick Connect failed.");
    } finally {
      setBusy(false);
    }
  }

  async function signIn(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      await login(server, username, password);
      localStorage.setItem("finplay.server", normalizeServer(server));
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not sign in.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="login">
      <div className="login-card">
        <div className="login-brand">
          <Wordmark height={52} />
        </div>
        {mode === "profiles" ? (
          <>
            <h1>Who's watching?</h1>
            <div className="profiles" data-row>
              {accounts.map((account, index) => (
                <button key={`${account.server}:${account.userId}`} className="profile" data-autofocus={index === 0 || undefined} onClick={() => switchTo(account)}>
                  <span className="profile-avatar">{account.username.slice(0, 1).toUpperCase()}</span>
                  <strong>{account.username}</strong>
                  <small>{account.server.replace(/^https?:\/\//, "")}</small>
                </button>
              ))}
              <button className="profile" onClick={() => setMode("quick")}>
                <span className="profile-avatar">+</span>
                <strong>Add account</strong>
              </button>
            </div>
          </>
        ) : (
          <form onSubmit={(event) => (mode === "password" ? void signIn(event) : (event.preventDefault(), void quickConnect()))}>
            <label className="field">
              <span>Server address</span>
              <input value={server} data-autofocus={!ready || undefined} inputMode="url" autoComplete="off" onChange={(event) => setServer(event.target.value)} />
            </label>
            {mode === "password" ? (
              <>
                <label className="field">
                  <span>Username</span>
                  <input value={username} autoComplete="username" onChange={(event) => setUsername(event.target.value)} />
                </label>
                <label className="field">
                  <span>Password</span>
                  <input type="password" value={password} autoComplete="current-password" onChange={(event) => setPassword(event.target.value)} />
                </label>
                <div className="actions">
                  <button className="btn btn-primary" type="submit" disabled={busy || !ready || !username}>
                    Sign in
                  </button>
                  <button className="btn" type="button" onClick={() => setMode("quick")}>
                    Use a code instead
                  </button>
                </div>
              </>
            ) : (
              <>
                {code ? (
                  <div className="quick">
                    <p>On your phone or computer, open Jellyfin or Finplay → Quick Connect, and enter</p>
                    <strong className="quick-code">{code}</strong>
                    <p className="muted">Waiting for approval…</p>
                  </div>
                ) : (
                  <p className="muted">Sign in with a code from a device that's already signed in. No typing a password with the remote.</p>
                )}
                <div className="actions">
                  <button className="btn btn-primary" type="submit" data-autofocus={ready || undefined} disabled={busy || !ready}>
                    {code ? "New code" : "Get a sign-in code"}
                  </button>
                  <button className="btn" type="button" onClick={() => setMode("password")}>
                    Use a password
                  </button>
                  {accounts.length ? (
                    <button className="btn" type="button" onClick={() => setMode("profiles")}>
                      Profiles
                    </button>
                  ) : null}
                </div>
              </>
            )}
            {error ? <p className="error">{error}</p> : null}
          </form>
        )}
      </div>
    </div>
  );
}
