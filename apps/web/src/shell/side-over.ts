// The narrow sidebar (only its icons, beside a column) opened over the page: when it opens and when it goes back.
// The mouse opens it after a very short rest and the keyboard at once; the two lines hold it open; what is chosen, Escape and a click beside it close it.
export const REST = 80,
  LEAVE = 200;
export interface Over {
  /** The sidebar is narrow: only then is there anything to open. */
  allow(narrow: boolean): void;
  hover(on: boolean): void;
  focus(on: boolean): void;
  /** The two lines: held open, or closed again. */
  hold(): void;
  /** Something was chosen, or Escape: closed at once, until the mouse has left and come again. */
  done(): void;
  /** A click beside it, or the keyboard gone on to the page: only what was held is let go. */
  release(): void;
  isOpen(): boolean;
  isHeld(): boolean;
}
export function sideOver(
  draw: (open: boolean) => void,
  later: (fn: () => void, ms: number) => number = (fn, ms) => window.setTimeout(fn, ms),
  never: (id: number) => void = (id) => clearTimeout(id),
): Over {
  let narrow = false,
    hovered = false,
    focused = false,
    held = false,
    quiet = false,
    open = false,
    due = 0;
  const wanted = () => narrow && (held || (!quiet && (hovered || focused)));
  const turn = () => {
    due = 0;
    if (open !== wanted()) draw((open = !open));
  };
  function update(ms: number) {
    never(due);
    due = 0;
    if (open !== wanted()) ms ? (due = later(turn, ms)) : turn();
  }
  return {
    allow(to) {
      if (to !== narrow) (narrow = to), (held = false), update(0);
    },
    hover(on) {
      if (on !== hovered) (hovered = on), (quiet &&= on), update(on ? REST : LEAVE);
    },
    focus(on) {
      (focused = on), (quiet &&= !on), update(on ? 0 : LEAVE);
    },
    hold() {
      (held = !held), (quiet = !held), update(0);
    },
    done() {
      (held = false), (quiet = true), update(0);
    },
    release() {
      if (held) (held = false), update(0);
    },
    isOpen: () => open,
    isHeld: () => held,
  };
}
