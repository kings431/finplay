#!/usr/bin/env node
// Receives the TV app's diagnostics (src/tv/diag.ts) over the local network.
//
//   node scripts/tvlog.mjs [port] [file]     default port 8099, file tv-log.txt
//
// Build the TV package with VITE_TV_LOG=http://<this computer>:8099/log so it reports here.

import { appendFileSync } from "node:fs";
import http from "node:http";

const port = Number(process.argv[2] ?? 8099);
const file = process.argv[3] ?? "tv-log.txt";

http
  .createServer((req, res) => {
    res.setHeader("Access-Control-Allow-Origin", "*");
    res.setHeader("Access-Control-Allow-Headers", "*");
    if (req.method !== "POST") {
      res.writeHead(204);
      res.end();
      return;
    }
    let body = "";
    req.on("data", (chunk) => (body += chunk));
    req.on("end", () => {
      try {
        const lines = JSON.parse(body).map((entry) => `${entry.at}  ${entry.kind.padEnd(18)} ${entry.detail}`);
        appendFileSync(file, `${lines.join("\n")}\n`);
        console.log(lines.join("\n"));
      } catch {
        // Not ours.
      }
      res.writeHead(204);
      res.end();
    });
  })
  .listen(port, "0.0.0.0", () => console.log(`Listening for the TV on port ${port}, writing ${file}`));
