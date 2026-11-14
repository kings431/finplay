import type { BaseItem } from "../types";

/** The channels the last live stream was picked from, so Channel Up/Down in the
 * player steps through the same list (all channels, sports, a game's channels). */
let lineup: BaseItem[] = [];
let last = "";

export function setLineup(channels: BaseItem[], playing?: string) {
  lineup = channels;
  if (playing) last = playing;
}

/** The channel last started from Live TV, to land on when coming back. */
export function lastChannel() {
  return last;
}

export function setLastChannel(id: string) {
  last = id;
}

/** The channel `step` places from `current` in the lineup, wrapping around. */
export function hasLineup() {
  return lineup.length > 0;
}

export function neighbour(current: string, step: number): BaseItem | null {
  if (!lineup.length) return null;
  const at = lineup.findIndex((channel) => channel.Id === current);
  if (at < 0) return lineup[0];
  return lineup[(at + step + lineup.length * 4) % lineup.length];
}
