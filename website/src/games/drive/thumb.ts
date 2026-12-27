// A tap uses the same input as a key. Sliding between the arrows, or
// between Brake and Gas, gives a continuous input on that pair alone.
export type PadSignal = { button: number; held: boolean; pointer: number; axis?: number };
type Pair = { left: HTMLButtonElement; right: HTMLButtonElement; middle: number; span: number };
type Contact = { node: HTMLButtonElement; start: number; pair: Pair | undefined; axis?: number };

export function thumbAxis(offset: number): number {
  // Leave a narrow strip at centre where a thumb can rest. The last
  // part of travel gives full lock at the centre of either arrow.
  const travel = Math.max(0, Math.min(1, (Math.abs(offset) - 0.075) / 0.925));
  return Math.sign(offset) * travel * (0.66 + 0.34 * travel);
}

function controls(button: HTMLButtonElement, key: number): Pair | undefined {
  const pad = button.parentElement;
  const [a, b] = key <= 2 ? [1, 2] : [8, 4];
  if (!pad || (key !== a && key !== b)) return;
  const left = pad.querySelector<HTMLButtonElement>(`[data-button="${a}"]`);
  const right = pad.querySelector<HTMLButtonElement>(`[data-button="${b}"]`);
  if (!left || !right) return;
  const lo = left.getBoundingClientRect();
  const hi = right.getBoundingClientRect();
  const x = lo.x + lo.width / 2;
  const span = (hi.x + hi.width / 2 - x) / 2;
  if (span < 1) return;
  return { left, right, middle: x + span, span };
}

// Browsers generally reserve :active for the first touch. Give each
// finger feedback and keep the surviving contacts lit after a release.
export class TouchPad {
  #contacts = new Map<number, Contact>();

  down(pointer: number, node: HTMLButtonElement, key: number, start: number) {
    const contact = { node, start, pair: controls(node, key) };
    this.#contacts.set(pointer, contact);
    node.toggleAttribute("data-held", true);
  }

  move(pointer: number, x: number) {
    const contact = this.#contacts.get(pointer);
    if (!contact?.pair) return;
    if (contact.axis === undefined && Math.abs(x - contact.start) < 6) return;
    const { middle, span } = contact.pair;
    contact.axis = thumbAxis((middle - x) / span);
    this.#show(contact);
    return contact.axis;
  }

  release(pointer: number) {
    const contact = this.#contacts.get(pointer);
    if (!contact) return;
    this.#contacts.delete(pointer);
    this.#show(contact);
  }

  clear() {
    for (const pointer of this.#contacts.keys()) this.release(pointer);
  }

  #show({ node, pair }: Contact) {
    let held = false,
      dragged = false,
      left = 0,
      right = 0;
    for (const contact of this.#contacts.values()) {
      if (contact.node === node && contact.axis === undefined) held = true;
      if (contact.axis === undefined || !pair || contact.pair?.left !== pair.left) continue;
      dragged = true;
      left = Math.max(left, contact.axis);
      right = Math.max(right, -contact.axis);
    }
    node.toggleAttribute("data-held", held);
    if (!pair) return;
    for (const side of ["left", "right"] as const) {
      const control = pair[side];
      if (dragged) {
        control.style.setProperty("--travel", (side === "left" ? left : right) * 100 + "%");
        control.dataset.thumb = side;
      } else {
        delete control.dataset.thumb;
        control.style.removeProperty("--travel");
      }
    }
  }
}
