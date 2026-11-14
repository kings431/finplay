// The TV build is its own app; the desktop and browser UI never loads there.
// The check is on the build mode itself so the unused side is left out of each bundle.
if (import.meta.env.MODE === "tv") void import("./tv/main").then((tv) => tv.startTv());
else void import("./desktop");
