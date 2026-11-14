/**
 * Remote control navigation for the TV app. Arrows move focus to the nearest
 * control in that direction; rows (`data-row`) remember where you were, so
 * coming back up lands on the same card; horizontal tracks (`data-track`) and
 * the page (`data-scroll`) scroll just enough to keep focus in view.
 *
 * Event driven only: nothing polls. Pages call `focusInitial` once their
 * content is in, and an arrow press with nothing focused picks something.
 */

const FOCUSABLE = 'button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), [tabindex="0"]';

/** The card each row last had focused. */
const lastInRow = new WeakMap<Element, HTMLElement>();

type Direction = "up" | "down" | "left" | "right";

function visible(element: HTMLElement) {
  if (element.closest("[inert], [aria-hidden='true']")) return false;
  const rect = element.getBoundingClientRect();
  return rect.width > 0 && rect.height > 0;
}

/** Where focus may go: inside the topmost open layer (a menu or dialog), else the whole app. */
function scope(): ParentNode {
  const layers = document.querySelectorAll<HTMLElement>("[data-layer]");
  return layers.length ? layers[layers.length - 1] : document;
}

function candidates() {
  return [...scope().querySelectorAll<HTMLElement>(FOCUSABLE)].filter(visible);
}

export function focusElement(element: HTMLElement | null | undefined) {
  if (!element) return false;
  element.focus({ preventScroll: true });
  reveal(element);
  return document.activeElement === element;
}

/** Focus the page's chosen first control (`data-autofocus`), else its first one. */
export function focusInitial(root: ParentNode = document) {
  const preferred = root.querySelector<HTMLElement>("[data-autofocus]");
  if (preferred && visible(preferred) && focusElement(preferred)) return true;
  const main = root.querySelector<HTMLElement>("[data-main]") ?? root;
  const first = [...main.querySelectorAll<HTMLElement>(FOCUSABLE)].find(visible);
  return focusElement(first);
}

/** Focus the element tagged `data-key={key}`, as when coming back to a page. */
export function focusKey(key: string | null | undefined) {
  if (!key) return false;
  const element = document.querySelector<HTMLElement>(`[data-key="${CSS.escape(key)}"]`);
  return Boolean(element && visible(element) && focusElement(element));
}

/** Focus where a row was left, else its first control. */
export function enterRow(row: Element | null) {
  if (!row) return false;
  const remembered = lastInRow.get(row);
  if (remembered?.isConnected && visible(remembered)) return focusElement(remembered);
  return focusElement([...row.querySelectorAll<HTMLElement>(FOCUSABLE)].find(visible));
}

function center(rect: DOMRect) {
  return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
}

function nearest(from: HTMLElement, direction: Direction, list: HTMLElement[]) {
  const origin = from.getBoundingClientRect();
  const a = center(origin);
  let best: HTMLElement | null = null;
  let bestScore = Infinity;
  for (const element of list) {
    if (element === from) continue;
    const rect = element.getBoundingClientRect();
    const b = center(rect);
    let along: number;
    let across: number;
    switch (direction) {
      case "right":
        if (rect.left < origin.right - 8 && b.x <= a.x + 8) continue;
        along = Math.max(0, rect.left - origin.right);
        across = Math.max(0, Math.abs(b.y - a.y) - (rect.height + origin.height) / 4);
        break;
      case "left":
        if (rect.right > origin.left + 8 && b.x >= a.x - 8) continue;
        along = Math.max(0, origin.left - rect.right);
        across = Math.max(0, Math.abs(b.y - a.y) - (rect.height + origin.height) / 4);
        break;
      case "down":
        if (rect.top < origin.bottom - 8 && b.y <= a.y + 8) continue;
        along = Math.max(0, rect.top - origin.bottom);
        across = Math.abs(b.x - a.x);
        break;
      case "up":
        if (rect.bottom > origin.top + 8 && b.y >= a.y - 8) continue;
        along = Math.max(0, origin.top - rect.bottom);
        across = Math.abs(b.x - a.x);
        break;
    }
    // Straight ahead wins over diagonal: sideways distance costs more.
    const score = along + across * (direction === "left" || direction === "right" ? 4 : 1.2);
    if (score < bestScore) {
      bestScore = score;
      best = element;
    }
  }
  return best;
}

/** Scroll the card's track and the page just enough to show it, without animation:
 * smooth scrolling repaints every frame, which a TV's CPU feels. */
export function reveal(element: HTMLElement) {
  const track = element.closest<HTMLElement>("[data-track]");
  if (track) {
    const box = track.getBoundingClientRect();
    const rect = element.getBoundingClientRect();
    const pad = Math.min(96, box.width * 0.08);
    if (rect.left < box.left + pad) track.scrollLeft -= box.left + pad - rect.left;
    else if (rect.right > box.right - pad) track.scrollLeft += rect.right - (box.right - pad);
  }
  const page = element.closest<HTMLElement>("[data-scroll]");
  if (page) {
    const box = page.getBoundingClientRect();
    // A whole row in view, with its heading.
    const row = element.closest<HTMLElement>("[data-row]") ?? element;
    const rect = row.getBoundingClientRect();
    const top = box.top + box.height * 0.12;
    const bottom = box.bottom - box.height * 0.08;
    if (element.hasAttribute("data-top") || row.hasAttribute("data-top")) page.scrollTop = 0;
    else if (rect.top < top) page.scrollTop -= top - rect.top;
    else if (rect.bottom > bottom) page.scrollTop += Math.min(rect.bottom - bottom, rect.top - top);
  }
}

/** The last thing focused outside the menu, for Right out of the menu. */
let lastContent: HTMLElement | null = null;

const inRail = (element: Element) => Boolean(element.closest("[data-rail]"));

function move(direction: Direction) {
  const active = document.activeElement as HTMLElement | null;
  const all = candidates();
  if (!active || active === document.body || !all.includes(active)) {
    focusInitial(scope() === document ? document : (scope() as HTMLElement));
    return;
  }
  const railFocused = inRail(active);
  if (railFocused) {
    // Up and down stay in the menu; Right goes back to where the page was left.
    if (direction === "right") {
      if (lastContent?.isConnected && visible(lastContent)) focusElement(lastContent);
      else focusInitial();
      return;
    }
    if (direction === "left") return;
    focusElement(nearest(active, direction, all.filter(inRail)));
    return;
  }
  // On the page, the menu is only reached by pressing Left with nothing further left.
  const list = all.filter((element) => !inRail(element));
  const row = active.closest("[data-row]");
  if (direction === "up" || direction === "down") {
    const target = nearest(active, direction, list);
    if (!target) return;
    const targetRow = target.closest("[data-row]");
    if (targetRow && targetRow !== row) {
      const remembered = lastInRow.get(targetRow);
      if (remembered && remembered.isConnected && visible(remembered)) {
        focusElement(remembered);
        return;
      }
    }
    focusElement(target);
    return;
  }
  // Left and right stay in the row while it has cards that way.
  if (row) {
    const target = nearest(active, direction, list.filter((element) => element.closest("[data-row]") === row));
    if (target) {
      focusElement(target);
      return;
    }
  }
  const target = nearest(active, direction, list);
  if (target) {
    focusElement(target);
    return;
  }
  if (direction === "left") focusRail();
}

/** Into the menu, on the page that's open. */
export function focusRail() {
  const rail = candidates().filter(inRail);
  return focusElement(rail.find((element) => element.classList.contains("active")) ?? rail[0]);
}

const DIRECTIONS: Record<string, Direction> = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right" };

export function installNav() {
  document.addEventListener("focusin", (event) => {
    const target = event.target as HTMLElement;
    const row = target.closest?.("[data-row]");
    if (row) lastInRow.set(row, target);
    if (target.closest && !target.closest("[data-rail]") && !target.closest("[data-layer]")) lastContent = target;
  });
  // Bubble phase: the player and open menus listen in capture and take the keys they want first.
  window.addEventListener("keydown", (event) => {
    if (event.defaultPrevented) return;
    const direction = DIRECTIONS[event.key];
    if (!direction) return;
    const active = document.activeElement;
    // Inside a text field Left and Right move the caret.
    if (active instanceof HTMLInputElement && (direction === "left" || direction === "right") && active.value) {
      const at = active.selectionStart ?? 0;
      if ((direction === "left" && at > 0) || (direction === "right" && at < active.value.length)) return;
    }
    event.preventDefault();
    move(direction);
  });
}
