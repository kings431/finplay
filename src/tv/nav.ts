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
  if (rect.width <= 0 || rect.height <= 0) return false;
  // A card slid out of its row's window can't be reached sideways from another row.
  const strip = element.closest("[data-track]");
  const window = strip?.parentElement?.getBoundingClientRect();
  if (window && (rect.right <= window.left + 2 || rect.left >= window.right - 2)) return false;
  return true;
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
  // Up and down go to the next row, however far sideways its nearest control is:
  // a small chip at the left edge still beats a card two rows down.
  if (direction === "up" || direction === "down") {
    const origin = from.getBoundingClientRect();
    const gap = (element: HTMLElement) => {
      const rect = element.getBoundingClientRect();
      if (direction === "down") return rect.top < origin.bottom - 8 && center(rect).y <= center(origin).y + 8 ? Infinity : Math.max(0, rect.top - origin.bottom);
      return rect.bottom > origin.top + 8 && center(rect).y >= center(origin).y - 8 ? Infinity : Math.max(0, origin.top - rect.bottom);
    };
    const gaps = list.map((element) => (element === from ? Infinity : gap(element)));
    const closest = Math.min(...gaps);
    if (closest !== Infinity) list = list.filter((_, index) => gaps[index] <= closest + 24);
  }
  return pick(from, direction, list);
}

/** How far sideways a control sits from another, for moving up or down: the
 * gap between their edges, with lined-up left edges breaking ties, so a wide
 * control (the search box) drops onto the first thing under it, not the middle. */
function beside(rect: DOMRect, origin: DOMRect) {
  const gap = Math.max(0, rect.left - origin.right, origin.left - rect.right);
  return gap + Math.abs(rect.left - origin.left) * 0.05;
}

function pick(from: HTMLElement, direction: Direction, list: HTMLElement[]) {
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
        across = beside(rect, origin);
        break;
      case "up":
        if (rect.bottom > origin.top + 8 && b.y >= a.y - 8) continue;
        along = Math.max(0, origin.top - rect.bottom);
        across = beside(rect, origin);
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

/** Where `element` sits inside `container`, in layout pixels: transforms
 * (the slide itself, a focused card's zoom) don't count. */
function offsetWithin(element: HTMLElement, container: HTMLElement, axis: "x" | "y") {
  let total = 0;
  let node: HTMLElement | null = element;
  while (node && node !== container) {
    total += axis === "x" ? node.offsetLeft : node.offsetTop;
    const parent = node.offsetParent as HTMLElement | null;
    // Stepped past the container: measure from it instead.
    if (parent && !container.contains(parent) && parent !== container) {
      return (axis === "x" ? element.getBoundingClientRect().left - container.getBoundingClientRect().left : element.getBoundingClientRect().top - container.getBoundingClientRect().top) + offset(container);
    }
    node = parent;
  }
  return total;
}

function offset(content: HTMLElement) {
  return Number(content.dataset.offset || 0);
}

/** Slides a row or page with a transform, so the TV's GPU moves it: scrolling
 * a box repaints it every frame on Chromium 85, which is what felt laggy. */
function slide(content: HTMLElement, axis: "x" | "y", to: number) {
  const rounded = Math.round(to);
  if (rounded === offset(content)) return;
  content.dataset.offset = String(rounded);
  content.style.transform = axis === "x" ? `translate3d(${-rounded}px, 0, 0)` : `translate3d(0, ${-rounded}px, 0)`;
}

/** Slide the card's row and the page just enough to show it (or, where the page
 * asks with data-snap="top", bring its row to the top). */
export function reveal(element: HTMLElement) {
  const strip = element.closest<HTMLElement>("[data-track]");
  const window = strip?.parentElement;
  if (strip && window) {
    const width = window.clientWidth;
    const pad = parseFloat(getComputedStyle(strip).paddingLeft) || 0;
    const left = offsetWithin(element, strip, "x");
    const right = left + element.offsetWidth;
    let current = offset(strip);
    if (left - current < pad) current = left - pad;
    else if (right - current > width - pad) current = right - (width - pad);
    const last = strip.lastElementChild as HTMLElement | null;
    const end = last ? offsetWithin(last, strip, "x") + last.offsetWidth + pad : 0;
    slide(strip, "x", Math.max(0, Math.min(current, end - width)));
  }
  const page = element.closest<HTMLElement>("[data-scroll]");
  const content = page?.firstElementChild as HTMLElement | null;
  if (page && content) {
    const height = page.clientHeight;
    const row = (element.closest<HTMLElement>("[data-row]") ?? element) as HTMLElement;
    const inside = content.contains(row) ? row : element;
    const top = offsetWithin(inside, content, "y");
    const bottom = top + inside.offsetHeight;
    let current = offset(content);
    if (element.hasAttribute("data-top") || inside.hasAttribute("data-top")) current = 0;
    else if (page.dataset.snap === "top") current = top - height * 0.02;
    // Lists like the guide keep the focused row a third of the way down, with what's next in view.
    else if (page.dataset.snap === "third") current = top - height * 0.3;
    else if (top - current < height * 0.1) current = top - height * 0.1;
    else if (bottom - current > height * 0.92) current = Math.min(bottom - height * 0.92, top - height * 0.1);
    const max = Math.max(0, content.offsetHeight - height);
    slide(content, "y", Math.max(0, Math.min(current, max)));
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
  // Left and right never leave a row: at its end Left opens the menu and Right stops.
  if (row) {
    const target = nearest(active, direction, list.filter((element) => element.closest("[data-row]") === row));
    if (target) focusElement(target);
    else if (direction === "left") focusRail();
    return;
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
  // Pages and rows move by transform. Focusing something the browser thinks is out of
  // view scrolls its box natively as well, which stacks on the transform and leaves the
  // focused card off screen; undo any such scroll and place the card properly.
  document.addEventListener(
    "scroll",
    (event) => {
      const box = event.target as HTMLElement;
      if (!(box instanceof HTMLElement) || !(box.hasAttribute("data-scroll") || box.querySelector(":scope > [data-track]"))) return;
      if (!box.scrollTop && !box.scrollLeft) return;
      box.scrollTop = 0;
      box.scrollLeft = 0;
      const active = document.activeElement as HTMLElement | null;
      if (active && box.contains(active)) reveal(active);
    },
    true,
  );
  // A focused control taken out of the page (a list refreshing, a prompt ending) leaves the
  // remote with nothing to move from; pick the page's first control rather than wait for a press.
  document.addEventListener("focusout", (event) => {
    if (event.relatedTarget) return;
    const left = event.target as HTMLElement;
    requestAnimationFrame(() => {
      if (left.isConnected || (document.activeElement && document.activeElement !== document.body)) return;
      const layer = scope();
      focusInitial(layer === document ? document : (layer as HTMLElement));
    });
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
