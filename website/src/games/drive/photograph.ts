import type { Exposure } from "./pupil";

export type Adjustment = "lens" | "stop" | "focus" | "ev";
export type PhotoAction =
  | Adjustment
  | "toggle"
  | "cycle"
  | "hide"
  | "reset"
  | "save"
  | "less"
  | "more";

export type PhotoStatus = {
  view: number;
  inside: boolean;
  hidden: boolean;
  adjustment: Adjustment;
  millimetres: number;
  focus: number;
  auto: boolean;
  stop: number;
  ev: number;
  samples: number;
  total: number;
  printable: boolean;
  ready: boolean;
};

type Pose = {
  yaw: number;
  pitch: number;
  radius: number;
  mm: number;
  pan: number;
  lift: number;
};
type Finger = { x: number; y: number; drag: boolean };

const clamp = (lo: number, x: number, hi: number) => Math.min(hi, Math.max(lo, x));
const stops = [1.4, 2, 2.8, 4, 5.6, 8, 11, 16];
const home = (): Pose => ({ yaw: -0.74, pitch: 0.13, radius: 5.2, mm: 41, pan: 0, lift: 0 });

// Start an orbit on the side the photographer was looking at. The
// previous camera may be under the roof, or a distant trackside lens.
function locate(head: Float32Array, model: Float32Array): Pose {
  if (head[28] !== 0 || !model.length) return home();
  const x = head[4]! - model[9]!;
  const y = head[5]! - model[10]! - 0.69;
  const z = head[6]! - model[11]!;
  const metres = Math.hypot(x, y, z);
  const radius = clamp(2, metres, 16);
  return {
    ...home(),
    radius,
    yaw: Math.atan2(x, z) - Math.atan2(model[6]!, model[8]!),
    pitch: clamp(-0.38, Math.atan2(y, Math.hypot(x, z)), 1.32),
    mm: clamp(16, ((12 / head[7]!) * radius) / Math.max(0.5, metres), 135),
  };
}

// A photograph owns only the controls and a short-lived local PNG.
// The simulation retains its current exposure, including mid-replay.
export class PhotoCamera {
  #canvas: HTMLCanvasElement;
  #notify: (state?: PhotoStatus) => void;
  #range: (u: number, v: number) => number;
  #pose = home();
  #original = home();
  #view = 1;
  #inside = false;
  #hidden = false;
  #adjustment: Adjustment = "lens";
  #stop = 2;
  #thirds = 0;
  #manual: number | undefined;
  #metres = 4;
  #mm = 41;
  #size = "";
  #total = 1;
  #count = 0;
  #epoch = 0;
  #file: { url: string; samples: number } | undefined;
  #name = "";
  #held = new Set<string>();
  #fingers = new Map<number, Finger>();
  #previous = -1;
  #centred = false;
  #released = false;
  #active = false;

  constructor(
    canvas: HTMLCanvasElement,
    notify: (state?: PhotoStatus) => void,
    range: (u: number, v: number) => number,
  ) {
    this.#canvas = canvas;
    this.#notify = notify;
    this.#range = range;
  }

  get active() {
    return this.#active;
  }

  #show() {
    if (!this.#active) return;
    this.#notify({
      view: this.#view,
      inside: this.#inside,
      hidden: this.#hidden,
      adjustment: this.#adjustment,
      millimetres: Math.round(this.#mm),
      focus: this.#manual ?? this.#metres,
      auto: this.#manual === undefined,
      stop: stops[this.#stop]!,
      ev: this.#thirds / 3,
      samples: this.#count,
      total: this.#total,
      printable:
        !!this.#file &&
        this.#count > 0 &&
        (this.#count < this.#total || this.#file.samples === this.#total),
      ready: this.#file?.samples === this.#total,
    });
  }

  #restart() {
    this.#epoch++;
    this.#count = 0;
    this.#drop();
  }

  #drop() {
    if (this.#file) URL.revokeObjectURL(this.#file.url);
    this.#file = undefined;
  }

  #cache() {
    const epoch = this.#epoch;
    const samples = this.#count;
    this.#canvas.toBlob((blob) => {
      if (!blob || this.#epoch !== epoch || samples <= (this.#file?.samples ?? 0)) return;
      this.#drop();
      this.#file = { url: URL.createObjectURL(blob), samples };
      this.#show();
    }, "image/png");
  }

  open(head: Float32Array, model: Float32Array) {
    this.#active = true;
    this.#original = locate(head, model);
    this.#name = "Apex-Ink-" + (head[15] ?? 0).toFixed(3);
    this.#inside = head[28] !== 0;
    this.#mm = 12 / head[7]!;
    this.#total = 1;
    this.#hidden = false;
    this.#previous = -1;
    this.#centred = false;
    this.#released = false;
    this.act("reset");
  }

  release() {
    this.#held.clear();
    this.#fingers.clear();
    this.#previous = -1;
  }

  close() {
    this.#active = false;
    this.release();
    this.#restart();
    this.#notify();
  }

  #move(yaw: number, pitch: number, zoom: number, pan: number, lift: number) {
    if (!(yaw || pitch || zoom || pan || lift)) return;
    this.#view = 2;
    const p = this.#pose;
    p.yaw = (p.yaw + yaw) % (2 * Math.PI);
    p.pitch = clamp(-0.38, p.pitch + pitch, 1.32);
    p.radius = clamp(0.95, p.radius * Math.exp(zoom), 16);
    p.pan = clamp(-1.9, p.pan + pan, 1.9);
    p.lift = clamp(-1.2, p.lift + lift, 1.2);
    this.#restart();
  }

  #adjust(control: Adjustment, delta: number) {
    this.#adjustment = control;
    if (control === "ev") this.#thirds = clamp(-9, this.#thirds + delta, 9);
    else if (control === "lens") {
      this.#view = 2;
      this.#pose.mm = clamp(16, Math.round(this.#pose.mm * Math.exp(delta * 0.085)), 135);
    } else if (control === "focus") {
      this.#manual = clamp(0.35, (this.#manual ?? this.#metres) * Math.exp(delta * 0.046), 250);
    } else this.#stop = clamp(0, this.#stop + delta, stops.length - 1);
    this.#restart();
  }

  act(action: Exclude<PhotoAction, "toggle">) {
    if (!this.#active) return;
    switch (action) {
      case "hide":
        this.#hidden = !this.#hidden;
        break;
      case "save": {
        if (this.#file && (this.#count < this.#total || this.#file.samples === this.#total)) {
          const a = document.createElement("a");
          a.href = this.#file.url;
          a.download = this.#name + "-" + this.#view + ".png";
          a.click();
        }
        break;
      }
      case "cycle":
        this.#view = (this.#view % 5) + 1;
        this.#manual = undefined;
        this.#restart();
        break;
      case "reset":
        this.#view = 1;
        this.#pose = { ...this.#original };
        this.#manual = undefined;
        this.#thirds = 0;
        this.#stop = 2;
        this.#adjustment = this.#inside ? "ev" : "lens";
        this.#restart();
        break;
      case "less":
      case "more":
        this.#adjust(this.#adjustment, action === "less" ? -1 : 1);
        break;
      default:
        if (action === "focus" && this.#adjustment === "focus" && this.#manual !== undefined) {
          this.#manual = undefined;
          this.#restart();
        }
        this.#adjustment = action;
    }
    this.#show();
  }

  key(code: string, repeat: boolean) {
    const taps: Record<string, Exclude<PhotoAction, "toggle">> = {
      KeyC: "cycle",
      KeyH: "hide",
      KeyR: "reset",
      Enter: "save",
      NumpadEnter: "save",
    };
    const tapsOnce = taps[code];
    if (tapsOnce) {
      if (!repeat) this.act(tapsOnce);
      return true;
    }
    switch (code) {
      case "KeyQ":
      case "KeyE":
        if (!this.#inside) this.#adjust("stop", code === "KeyQ" ? -1 : 1);
        break;
      case "Comma":
      case "Period":
        if (!this.#inside) this.#adjust("focus", code === "Comma" ? -1 : 1);
        break;
      case "BracketLeft":
      case "BracketRight":
        this.#adjust("lens", code === "BracketLeft" ? -1 : 1);
        break;
      case "KeyZ":
      case "KeyX":
        this.#adjust("ev", code === "KeyZ" ? -1 : 1);
        break;
      case "ArrowUp":
      case "ArrowDown":
      case "ArrowLeft":
      case "ArrowRight":
      case "KeyA":
      case "KeyD":
      case "KeyW":
      case "KeyS":
      case "Equal":
      case "Minus":
      case "NumpadAdd":
      case "NumpadSubtract":
        this.#held.add(code);
        break;
      case "Space":
        break;
      default:
        return false;
    }
    return true;
  }

  up(code: string) {
    this.#held.delete(code);
  }

  wheel(delta: number) {
    this.#move(0, 0, clamp(-0.26, delta * 0.0013, 0.26), 0, 0);
  }

  start(event: PointerEvent) {
    this.#canvas.setPointerCapture(event.pointerId);
    this.#fingers.set(event.pointerId, {
      x: event.clientX,
      y: event.clientY,
      drag: this.#fingers.size > 0,
    });
    if (this.#fingers.size > 1) for (const finger of this.#fingers.values()) finger.drag = true;
  }

  drag(event: PointerEvent) {
    const finger = this.#fingers.get(event.pointerId);
    if (!finger) return;
    const dx = event.clientX - finger.x,
      dy = event.clientY - finger.y;
    if (!finger.drag && Math.hypot(dx, dy) < 4) return;
    finger.drag = true;
    const h = Math.max(1, this.#canvas.clientHeight);
    const other = Array.from(this.#fingers.values()).find((p) => p !== finger);
    if (other || event.shiftKey) {
      const span = ((24 / this.#pose.mm) * this.#pose.radius) / (other ? 2 : 1);
      const zoom = other
        ? Math.log(
            Math.max(8, Math.hypot(finger.x - other.x, finger.y - other.y)) /
              Math.max(8, Math.hypot(event.clientX - other.x, event.clientY - other.y)),
          )
        : 0;
      this.#move(0, 0, zoom, (-dx / h) * span, (dy / h) * span);
    } else this.#move((-dx / h) * 2.7, (dy / h) * 1.7, 0, 0, 0);
    finger.x = event.clientX;
    finger.y = event.clientY;
  }

  end(event: PointerEvent) {
    const f = this.#fingers.get(event.pointerId);
    this.#fingers.delete(event.pointerId);
    if (!f || f.drag || event.type !== "pointerup") return;
    if (this.#hidden) this.act("hide");
    else if (this.#count && !this.#inside) {
      const box = this.#canvas.getBoundingClientRect();
      this.#manual = clamp(
        0.35,
        this.#range((event.clientX - box.left) / box.width, (event.clientY - box.top) / box.height),
        250,
      );
      this.#adjustment = "focus";
      this.#restart();
    }
  }

  // Return true for a fresh Back press. Ignore the opening gesture
  // until the right stick has actually come back to rest.
  move(seconds: number, pad?: Gamepad) {
    const dt = clamp(0, seconds, 0.075);
    const held = (s: string) => Number(this.#held.has(s));
    const axis = (i: number) => {
      const x = pad?.axes[i] ?? 0;
      return Math.sign(x) * Math.max(0, (Math.abs(x) - 0.15) / 0.85) ** 1.45;
    };
    const button = (i: number) => pad?.buttons[i]?.value ?? 0;
    const mask = pad?.buttons.reduce((a, b, i) => (b.pressed ? a | (1 << i) : a), 0) ?? 0;
    const tap = mask & ~this.#previous;
    this.#previous = mask;
    if (tap & 2) return true;
    if (tap & 1) this.act("save");
    if (tap & 4) this.act("hide");
    if (tap & 8) this.act("cycle");
    if (tap & 512) this.act("reset");
    if (tap & 48) this.#adjust("ev", tap & 16 ? -1 : 1);
    if (!this.#inside && tap & 12288) this.#adjust("stop", tap & 4096 ? -1 : 1);
    if (tap & 49152) this.#adjust("lens", tap & 16384 ? -1 : 1);
    // A held steering angle or accelerator at the moment of a
    // freeze should never pull the camera off the original view.
    this.#centred ||= axis(2) === 0 && axis(3) === 0;
    this.#released ||= axis(0) === 0 && axis(1) === 0 && button(6) < 0.04 && button(7) < 0.04;
    this.#move(
      dt * 1.62 * (held("ArrowRight") - held("ArrowLeft") + (this.#released ? axis(0) : 0)),
      dt * 0.84 * (held("ArrowUp") - held("ArrowDown") - (this.#released ? axis(1) : 0)),
      dt *
        (held("Minus") +
          held("NumpadSubtract") -
          held("Equal") -
          held("NumpadAdd") +
          (this.#released ? button(6) - button(7) : 0)),
      dt * (held("KeyD") - held("KeyA") + (this.#centred ? axis(2) : 0)),
      dt * (held("KeyW") - held("KeyS") - (this.#centred ? axis(3) : 0)),
    );
    return false;
  }

  // Only a new composition needs to enter Squid. Subsequent rays
  // reuse its exact mesh instances, water, debris and animated poses.
  prepare(
    density: number,
    economy: boolean,
    load: (input: Float32Array) => Float32Array,
  ): Exposure | undefined {
    const w = this.#canvas.width,
      h = this.#canvas.height;
    const size = w + "x" + h;
    if (size !== this.#size) {
      this.#size = size;
      this.#restart();
    }
    if (this.#count >= this.#total) return undefined;
    if (!this.#count) {
      const p = this.#pose;
      const head = load(
        new Float32Array([
          1 / 60,
          0,
          0,
          w,
          h,
          0,
          0,
          0,
          0,
          Number(economy),
          0,
          0,
          0,
          0,
          density,
          0,
          this.#view,
          p.yaw,
          p.pitch,
          p.radius,
          p.mm,
          p.pan,
          p.lift,
        ]),
      );
      this.#inside = head[28] !== 0;
      if (this.#inside) this.#adjustment = "ev";
      this.#mm = 12 / head[7]!;
      const range =
        (head[4]! - head[20]!) * head[16]! +
        (head[5]! - head[21]! + 0.39) * head[17]! +
        (head[6]! - head[22]!) * head[18]!;
      this.#metres = clamp(0.55, range - 0.75, 200);
      this.#total = economy ? 9 : this.#inside ? 17 : this.#mm > 64 && this.#stop < 4 ? 65 : 33;
    }
    return {
      distance: this.#manual ?? this.#metres,
      stop: this.#inside ? Infinity : stops[this.#stop]!,
      ev: this.#thirds / 3,
    };
  }

  exposed() {
    this.#count++;
    // Encode only a settled view. Moving the lens restarts at ray one.
    if (this.#count === 9 || this.#count === this.#total) this.#cache();
    if (this.#count % 4 === 1) this.#show();
  }
}
