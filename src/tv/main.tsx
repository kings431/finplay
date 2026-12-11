import { createRoot } from "react-dom/client";
import { installTv } from "../tv";
import { installCrashReporting } from "../crash";
import { setDeviceName } from "../jellyfin";
import { deviceName } from "../player";
import { TvApp } from "./TvApp";
import { installNav } from "./nav";
import { installDiag } from "./diag";
import "./tv.css";

/** The TV app (Samsung and Fire TV): its own lean screens on the shared session, playback and Play on. */
export async function startTv() {
  installTv();
  installDiag();
  installNav();
  installCrashReporting();
  setDeviceName(await deviceName());
  createRoot(document.getElementById("root")!).render(<TvApp />);
}
