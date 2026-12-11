#!/usr/bin/env node
// Fire TV (Android) package: the same TV bundle as the Samsung .wgt, in the firetv/ app.
//
//   node scripts/firetv.mjs build [--skip-web] [--optional]
//        Finplay-FireTV.apk in dist-tv-packages/, versioned from package.json.
//        --skip-web reuses dist-tv/ (npm run tv:build has just made it for Samsung);
//        --optional skips with a note, instead of failing, when Java or the Android SDK is missing.
//   node scripts/firetv.mjs dev [host]
//        "Finplay" that opens http://<host>:1420, so `npm run tv` changes show on the Fire TV live.
//   node scripts/firetv.mjs install <fire-tv-ip> [apk]
//        Installs over adb (turn on ADB debugging on the Fire TV first).
//
// Needs JDK 17+, the Android SDK (ANDROID_HOME, or the default Android Studio location) and
// Gradle (a firetv/gradlew wrapper if there is one, else `gradle` on the PATH).
//
// Releases must all be signed with the same key, or Fire TV won't take them as updates:
//   FINPLAY_KEYSTORE=/path/to/finplay.jks FINPLAY_KEYSTORE_PASSWORD=... [FINPLAY_KEY_ALIAS=finplay]
// Without them the APK is signed with this computer's debug key, fine for trying it out.

import { execFileSync, spawnSync } from "node:child_process";
import { copyFileSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, networkInterfaces, platform } from "node:os";
import { join, resolve } from "node:path";

const root = resolve(import.meta.dirname, "..");
const app = join(root, "firetv");
const version = JSON.parse(readFileSync(join(root, "package.json"), "utf8")).version;
const args = process.argv.slice(2);
const flags = new Set(args.filter((arg) => arg.startsWith("--")));
const [command = "build", ...rest] = args.filter((arg) => !arg.startsWith("--"));
const windows = platform() === "win32";
const out = join(root, "dist-tv-packages");
const apkName = "Finplay-FireTV.apk";

function androidHome() {
  const candidates = [
    process.env.ANDROID_HOME,
    process.env.ANDROID_SDK_ROOT,
    windows ? join(process.env.LOCALAPPDATA ?? "", "Android", "Sdk") : null,
    join(homedir(), "Library", "Android", "sdk"),
    join(homedir(), "Android", "Sdk"),
  ];
  return candidates.find((path) => path && existsSync(path)) ?? null;
}

function gradle() {
  const wrapper = join(app, windows ? "gradlew.bat" : "gradlew");
  if (existsSync(wrapper)) return wrapper;
  try {
    execFileSync(windows ? "where" : "which", ["gradle"], { stdio: "ignore" });
    return windows ? "gradle.bat" : "gradle";
  } catch {
    return null;
  }
}

function javaMajor() {
  // Gradle uses JAVA_HOME when it's set, so that's the Java that counts.
  const home = process.env.JAVA_HOME;
  const bundled = home ? join(home, "bin", windows ? "java.exe" : "java") : "";
  const java = bundled && existsSync(bundled) ? bundled : "java";
  // `java -version` writes to stderr.
  const result = spawnSync(java, ["-version"], { encoding: "utf8" });
  return parseJava(`${result.stdout ?? ""}${result.stderr ?? ""}`);
}

function parseJava(text) {
  const match = /version "(\d+)(?:\.(\d+))?/.exec(text);
  if (!match) return 0;
  return match[1] === "1" ? Number(match[2]) : Number(match[1]);
}

function missingTools() {
  const missing = [];
  if (javaMajor() < 17) missing.push("JDK 17 or newer (java on the PATH, or JAVA_HOME)");
  if (!androidHome()) missing.push("the Android SDK (set ANDROID_HOME)");
  if (!gradle()) missing.push("Gradle (on the PATH)");
  return missing;
}

/** The bundle and icons go into the Android project, then Gradle makes the APK. */
function assemble({ startUrl = "", skipWeb = false } = {}) {
  const missing = missingTools();
  if (missing.length) {
    const message = `Fire TV package not built: needs ${missing.join(", ")}.`;
    if (flags.has("--optional")) {
      console.warn(`\n${message}\nThe Samsung package is unaffected; CI builds the Fire TV one on each release.\n`);
      return null;
    }
    throw new Error(message);
  }

  const www = join(app, "app", "src", "main", "assets", "www");
  rmSync(www, { recursive: true, force: true });
  if (!startUrl) {
    if (!skipWeb) execFileSync("npx", ["vite", "build", "--mode", "tv"], { cwd: root, stdio: "inherit", shell: windows });
    const bundle = join(root, "dist-tv");
    if (!existsSync(join(bundle, "index.html"))) throw new Error("No TV build in dist-tv/; run without --skip-web.");
    mkdirSync(www, { recursive: true });
    // Tizen's config.xml and icon belong to the Samsung package only.
    cpSync(bundle, www, { recursive: true, filter: (path) => !/[\\/](config\.xml|icon\.png)$/.test(path) });
    // Laid out at 1920 wide as on Samsung (Android otherwise reports a 1080p TV as 960),
    // and without Samsung's webapis.js, which doesn't exist here.
    const index = join(www, "index.html");
    const html = readFileSync(index, "utf8")
      .replace(/<meta name="viewport"[^>]*>/, '<meta name="viewport" content="width=1920, user-scalable=no" />')
      .replace(/\s*<script src="\$WEBAPIS\/webapis\/webapis\.js"><\/script>/, "");
    writeFileSync(index, html);
  }

  // The launcher icons are the desktop app's Android set.
  const res = join(app, "app", "src", "main", "res");
  const icons = join(root, "src-tauri", "icons", "android");
  for (const dir of readdirSync(icons)) cpSync(join(icons, dir), join(res, dir), { recursive: true });

  const env = { ...process.env, ANDROID_HOME: androidHome() };
  execFileSync(gradle(), ["--no-daemon", "-q", "assembleRelease", `-PfinplayVersion=${version}`, `-PstartUrl=${startUrl}`], {
    cwd: app,
    stdio: "inherit",
    env,
    shell: windows,
  });
  const built = join(app, "app", "build", "outputs", "apk", "release", "app-release.apk");
  mkdirSync(out, { recursive: true });
  const target = join(out, startUrl ? "Finplay-FireTV-dev.apk" : apkName);
  copyFileSync(built, target);
  console.log(`Fire TV package: ${target}${process.env.FINPLAY_KEYSTORE ? "" : " (debug-signed: set FINPLAY_KEYSTORE for releases)"}`);
  return target;
}

function lanAddress() {
  const addresses = Object.values(networkInterfaces())
    .flat()
    .filter((entry) => entry && entry.family === "IPv4" && !entry.internal)
    .map((entry) => entry.address);
  return addresses.find((address) => address.startsWith("192.168.")) ?? addresses[0];
}

function adb() {
  const home = androidHome();
  const tool = home ? join(home, "platform-tools", windows ? "adb.exe" : "adb") : null;
  return tool && existsSync(tool) ? tool : "adb";
}

if (command === "build") {
  assemble({ skipWeb: flags.has("--skip-web") });
} else if (command === "dev") {
  const host = rest[0] ?? lanAddress();
  if (!host) throw new Error("No network address found; pass one: node scripts/firetv.mjs dev 192.168.x.x");
  assemble({ startUrl: `http://${host}:1420/` });
} else if (command === "install") {
  const [device, apk = join(out, apkName)] = rest;
  if (!device) throw new Error("Pass the Fire TV's address: node scripts/firetv.mjs install 192.168.x.x");
  const target = device.includes(":") ? device : `${device}:5555`;
  execFileSync(adb(), ["connect", target], { stdio: "inherit" });
  execFileSync(adb(), ["-s", target, "install", "-r", apk], { stdio: "inherit" });
  execFileSync(adb(), ["-s", target, "shell", "monkey", "-p", "app.finplay.tv", "-c", "android.intent.category.LAUNCHER", "1"], { stdio: "ignore" });
  console.log("Installed and opened on the Fire TV.");
} else {
  console.error(`Unknown command "${command}". Use build, dev or install.`);
  process.exit(1);
}
