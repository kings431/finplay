import { createRoot } from "react-dom/client";
import { installTv } from "../tv";
import { installCrashReporting } from "../crash";
import { setDeviceName } from "../jellyfin";
import { deviceName } from "../player";
import { TvApp } from "./TvApp";
import { installNav } from "./nav";
import "./tv.css";

/** The Samsung TV app: its own lean screens on the shared session, playback and Play on. */
export async function startTv() {
  installTv();
  installNav();
  installCrashReporting();
  setDeviceName(await deviceName());
  createRoot(document.getElementById("root")!).render(<TvApp />);
}
