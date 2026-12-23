import { loadGuest, type Start } from "./guest";
import { Synth } from "./sound";

const WIDTH = 320;
const HEIGHT = 200;
const AREA = WIDTH * HEIGHT;
const STEP_MS = 1000 / 60;
const FIRE = 16;
const START = 64;

/** The buttons of the pad, and the keys that press them. */
const KEYS: Record<string, number> = {
  ArrowLeft: 1,
  KeyA: 1,
  ArrowRight: 2,
  KeyD: 2,
  ArrowUp: 4,
  KeyW: 4,
  ArrowDown: 8,
  KeyS: 8,
  Space: 16,
  KeyZ: 16,
  ShiftLeft: 32,
  ShiftRight: 32,
  KeyX: 32,
  Enter: START,
};

/**
 * Runs a game that draws 320 by 200 pixels. Sixty times a second it is told
 * which buttons are down and where the pointer is, and answers with a picture.
 */
export const startScreen: Start = async (canvas, url, { seed, onRest }) => {
  const context = canvas.getContext("2d");
  if (!context) throw new Error("no 2D canvas");
  const guest = await loadGuest(url, seed);
  const synth = new Synth();
  const image = new ImageData(WIDTH, HEIGHT);
  const picture = new Uint32Array(image.data.buffer);
  const input = new Float32Array(5);
  canvas.width = WIDTH;
  canvas.height = HEIGHT;

  // The left mouse button and the space bar press the same button of the pad, so each source keeps its own.
  const down = new Map<string, number>();
  let tapped = 0;
  let clicked = false;
  let pointerX = WIDTH / 2;
  let pointerY = HEIGHT / 2;

  const press = (source: string, button: number) => {
    if (!down.has(source)) tapped |= button;
    down.set(source, button);
  };

  function step(): void {
    let held = tapped;
    for (const button of down.values()) held |= button;
    input.set([held, tapped, pointerX, pointerY, clicked ? 1 : 0]);
    tapped = 0;
    clicked = false;
    guest.step(input, (reply) => {
      picture.set(reply.subarray(0, AREA));
      synth.play(reply[AREA] ?? 0);
    });
  }

  let begun = false;
  let running = false;
  let frame = 0;
  let due = 0;

  function tick(now: number): void {
    frame = 0;
    if (!running) return;
    // The game counts time in steps, so a slow frame takes two and a fast screen waits.
    let steps = 0;
    while (now >= due && steps < 3) {
      step();
      due += STEP_MS;
      steps++;
    }
    if (now > due) due = now;
    if (steps) context?.putImageData(image, 0, 0);
    frame = requestAnimationFrame(tick);
  }

  const place = (event: PointerEvent) => {
    const box = canvas.getBoundingClientRect();
    pointerX = ((event.clientX - box.left) / box.width) * WIDTH;
    pointerY = ((event.clientY - box.top) / box.height) * HEIGHT;
  };

  const events = new AbortController();
  const { signal } = events;
  canvas.addEventListener("pointermove", place, { signal });
  canvas.addEventListener(
    "pointerdown",
    (event) => {
      place(event);
      synth.wake();
      clicked = true;
      if (event.pointerType === "mouse") press("mouse", FIRE);
    },
    { signal },
  );
  window.addEventListener("pointerup", () => down.delete("mouse"), { signal });
  canvas.addEventListener(
    "keydown",
    (event) => {
      const button = KEYS[event.code];
      if (!button || event.ctrlKey || event.metaKey || event.altKey) return;
      event.preventDefault();
      synth.wake();
      if (!event.repeat) press(event.code, button);
    },
    { signal },
  );
  canvas.addEventListener("keyup", (event) => down.delete(event.code), { signal });
  canvas.addEventListener("focus", () => onRest?.(false), { signal });
  canvas.addEventListener(
    "blur",
    () => {
      down.clear();
      onRest?.(true);
    },
    { signal },
  );
  // The page's touch buttons speak for themselves.
  canvas.addEventListener(
    "pad",
    (event) => {
      const { button, held } = (event as CustomEvent<{ button: number; held: boolean }>).detail;
      synth.wake();
      if (held) press(`pad${button}`, button);
      else down.delete(`pad${button}`);
    },
    { signal },
  );

  step();
  context.putImageData(image, 0, 0);

  return {
    play() {
      synth.wake();
      canvas.focus({ preventScroll: true });
      // Every game shows itself off until somebody presses start.
      if (!begun) tapped |= START;
      begun = true;
    },
    setRunning(next) {
      if (running === next) return;
      running = next;
      if (running) {
        due = performance.now();
        frame = requestAnimationFrame(tick);
      } else {
        cancelAnimationFrame(frame);
        down.clear();
      }
    },
    setMuted(muted) {
      synth.muted = muted;
    },
    dispose() {
      running = false;
      cancelAnimationFrame(frame);
      events.abort();
      synth.dispose();
    },
  };
};
