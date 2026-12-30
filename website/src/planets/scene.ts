import { loadPainter, type Painter } from "./guest";
import wasm from "./planets.wasm?url";

export type PlanetsScene = {
  turnBy(radians: number): void;
  setRunning(running: boolean): void;
  setReducedMotion(reduced: boolean): void;
  dispose(): void;
};

/** The system a visitor sees first. Picked by eye: every world is in view and none overlap. */
const FIRST_SEED = 26;
/** How wide one of the program's pixels is drawn, in CSS pixels, give or take rounding. */
const PIXEL = 2.75;
/** The fewest and the most pixels the program is asked for across the canvas. */
const NARROWEST = 190;
const WIDEST = 600;
/** No screen needs more frames than this of a slow orbit. */
const FRAME_MS = 1000 / 60;

/**
 * Runs the Squid program on a canvas. The program draws a whole frame from six
 * numbers, so everything here is bookkeeping: how many pixels to ask for, what
 * time it is, and which way the visitor has turned the view.
 */
export async function startPlanets(
  canvas: HTMLCanvasElement,
  host: HTMLElement,
  options: { reducedMotion: boolean },
): Promise<PlanetsScene> {
  const context = canvas.getContext("2d");
  if (!context) throw new Error("no 2D canvas");
  const paint: Painter = await loadPainter(wasm);

  let width = 0;
  let height = 0;
  let time = 0;
  let turn = 0.3;
  let tip = 0;
  let seed = FIRST_SEED;
  let turnSpeed = 0;

  let running = false;
  let reducedMotion = options.reducedMotion;
  let frame = 0;
  let last = 0;
  let drawn = 0;
  let slow = false;
  let disposed = false;

  const input = new Float32Array(6);

  function draw(): void {
    if (width < 16 || height < 16) return;
    input.set([width, height, time, turn, tip, seed]);
    const start = performance.now();
    const pixels = paint(input);
    // A machine that needs most of a frame to draw one gets half as many.
    slow = performance.now() - start > 9;
    if (pixels.length === width * height * 4) {
      context?.putImageData(new ImageData(pixels, width, height), 0, 0);
    }
  }

  function tick(now: number): void {
    frame = 0;
    if (!running || disposed) return;
    const dt = Math.min((now - last) / 1000, 0.1);
    last = now;

    turn += turnSpeed * dt;
    turnSpeed *= Math.exp(-2.2 * dt);
    const coasting = Math.abs(turnSpeed) > 0.004;
    if (!reducedMotion) time += dt;

    if (now - drawn >= (slow ? 2 : 1) * FRAME_MS - 2) {
      drawn = now;
      draw();
    }
    // With motion reduced the picture only changes while the visitor is turning it.
    if (!reducedMotion || coasting || dragging) request();
  }

  function request(): void {
    if (!frame && running && !disposed) {
      frame = requestAnimationFrame(tick);
    }
  }

  function wake(): void {
    last = performance.now();
    if (running) request();
  }

  /** Asks the program for whole pixels: each one covers the same number of screen pixels. */
  function layout(): void {
    const box = host.getBoundingClientRect();
    if (box.width < 1 || box.height < 1) return;
    const ratio = window.devicePixelRatio || 1;
    const across = Math.min(Math.max(box.width / PIXEL, NARROWEST), WIDEST);
    const unit = Math.max(1, Math.round((box.width * ratio) / across));
    const nextWidth = Math.ceil((box.width * ratio) / unit);
    const nextHeight = Math.ceil((box.height * ratio) / unit);
    if (nextWidth !== width || nextHeight !== height) {
      width = nextWidth;
      height = nextHeight;
      canvas.width = width;
      canvas.height = height;
    }
    // The canvas may be a sliver larger than its box; centre it on whole screen pixels.
    const cssWidth = (width * unit) / ratio;
    const cssHeight = (height * unit) / ratio;
    canvas.style.width = `${cssWidth}px`;
    canvas.style.height = `${cssHeight}px`;
    canvas.style.left = `${Math.round(((box.width - cssWidth) / 2) * ratio) / ratio}px`;
    canvas.style.top = `${Math.round(((box.height - cssHeight) / 2) * ratio) / ratio}px`;
    draw();
  }

  // --- turning it, and dealing a new one ---

  let dragging = false;
  let pointer = -1;
  let lastX = 0;
  let lastY = 0;
  let travel = 0;
  let lastMove = 0;

  function deal(): void {
    seed = 1 + Math.floor(Math.random() * 60000);
    if (running) draw();
  }

  const onPointerDown = (event: PointerEvent) => {
    if (event.button !== 0 && event.pointerType === "mouse") return;
    dragging = true;
    pointer = event.pointerId;
    lastX = event.clientX;
    lastY = event.clientY;
    travel = 0;
    turnSpeed = 0;
    lastMove = performance.now();
    canvas.setPointerCapture(pointer);
    canvas.dataset.dragging = "";
    wake();
  };

  const onPointerMove = (event: PointerEvent) => {
    if (!dragging || event.pointerId !== pointer) return;
    const dx = event.clientX - lastX;
    const dy = event.clientY - lastY;
    lastX = event.clientX;
    lastY = event.clientY;
    travel += Math.abs(dx) + Math.abs(dy);
    const now = performance.now();
    const dt = Math.max((now - lastMove) / 1000, 1 / 240);
    lastMove = now;
    turn += dx * 0.006;
    tip = Math.min(Math.max(tip - dy * 0.0025, -0.18), 0.3);
    turnSpeed = 0.7 * turnSpeed + 0.3 * ((dx * 0.006) / dt);
    wake();
  };

  const onPointerUp = (event: PointerEvent) => {
    if (!dragging || event.pointerId !== pointer) return;
    dragging = false;
    delete canvas.dataset.dragging;
    if (canvas.hasPointerCapture(pointer)) canvas.releasePointerCapture(pointer);
    // A press that never became a drag deals a new system.
    if (event.type === "pointerup" && travel < 6) {
      turnSpeed = 0;
      deal();
    } else {
      // Let go, it coasts to a stop, unless the visitor asked for less motion.
      turnSpeed = reducedMotion ? 0 : Math.min(Math.max(turnSpeed, -4), 4);
    }
    wake();
  };

  const onKeyDown = (event: KeyboardEvent) => {
    if (event.key === "ArrowLeft") turn -= 0.2;
    else if (event.key === "ArrowRight") turn += 0.2;
    else if (event.key === "ArrowUp") tip = Math.min(tip + 0.06, 0.3);
    else if (event.key === "ArrowDown") tip = Math.max(tip - 0.06, -0.18);
    else if (event.key === "Enter" || event.key === " ") deal();
    else return;
    event.preventDefault();
    if (running) draw();
    wake();
  };

  canvas.addEventListener("pointerdown", onPointerDown);
  canvas.addEventListener("pointermove", onPointerMove);
  canvas.addEventListener("pointerup", onPointerUp);
  canvas.addEventListener("pointercancel", onPointerUp);
  canvas.addEventListener("keydown", onKeyDown);

  const resize = new ResizeObserver(layout);
  resize.observe(host);
  layout();

  return {
    turnBy(radians) {
      turn += radians;
    },
    setRunning(next) {
      if (running === next) return;
      running = next;
      if (running) {
        draw();
        wake();
      } else if (frame) {
        cancelAnimationFrame(frame);
        frame = 0;
      }
    },
    setReducedMotion(next) {
      reducedMotion = next;
      if (next) turnSpeed = 0;
      wake();
    },
    dispose() {
      disposed = true;
      cancelAnimationFrame(frame);
      resize.disconnect();
      canvas.removeEventListener("pointerdown", onPointerDown);
      canvas.removeEventListener("pointermove", onPointerMove);
      canvas.removeEventListener("pointerup", onPointerUp);
      canvas.removeEventListener("pointercancel", onPointerUp);
      canvas.removeEventListener("keydown", onKeyDown);
    },
  };
}
