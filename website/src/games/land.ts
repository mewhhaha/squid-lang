import { loadGuest, type Start } from "./guest";
import { Synth } from "./sound";

// The page's half of Inkblocks: it uploads the triangles the Squid program
// hands over and draws them. What they are is none of its business. The
// parcels are listed at the top of blocks/main.sq.

const PICTURES = 1;
const FIRM = 2;
const WET = 3;
const VISIBLE = 4;
const SKY = 5;
const WORLD = 6;
const HAND = 7;
const FLAT = 8;
const KEEPSAKE = 9;

const HEADER = 32;
const SLOTS = 1024;
const SAVE = "squid-inkblocks";

// A finger came down on the picture, which picks a slot at the foot of it.
const TOUCH = 1 << 20;
// A finger that rests this long on a stack takes half of it.
const LONG_MS = 350;

const KEYS: Record<string, number> = {
  KeyW: 1,
  ArrowUp: 1,
  KeyS: 2,
  ArrowDown: 2,
  KeyA: 4,
  ArrowLeft: 4,
  KeyD: 8,
  ArrowRight: 8,
  Space: 16,
  ShiftLeft: 32,
  ShiftRight: 32,
  KeyR: 64,
  KeyE: 128,
  KeyQ: 256,
  KeyG: 512,
  ...Object.fromEntries(Array.from({ length: 9 }, (_, n) => [`Digit${n + 1}`, 1 << (n + 11)])),
};

const FRAGMENT = `#version 300 es
precision mediump float;
uniform sampler2D atlas;
uniform vec3 mist;
uniform float cutoff;
in highp vec2 spot;
flat in highp vec2 corner;
in vec4 tone;
in float haze;
out vec4 colour;
void main() {
  // Stay inside the tile, or its neighbour in the atlas shows at the seams.
  vec4 ink = texture(atlas, (corner + clamp(spot, 0.02, 15.98)) / 256.0) * tone;
  if (ink.a < cutoff) discard;
  colour = vec4(mix(ink.rgb, mist, haze), ink.a);
}`;

// The land packs a corner into two words. See mesh.sq.
const LAND = `#version 300 es
precision highp float;
layout(location = 0) in uvec2 corner_words;
uniform mat4 view;
uniform vec3 origin;
uniform float light;
uniform float reach;
out highp vec2 spot;
flat out highp vec2 corner;
out vec4 tone;
out float haze;
float curve(float level) {
  float dim = 1.0 - level / 15.0;
  return (1.0 - dim) / (dim * 3.0 + 1.0);
}
void main() {
  uint a = corner_words.x;
  uint b = corner_words.y;
  vec3 place = vec3(a & 511u, (a >> 18) & 4095u, (a >> 9) & 511u) / 16.0 + origin;
  uint tile = (b >> 10) & 255u;
  spot = vec2(b & 31u, (b >> 5) & 31u);
  corner = vec2(tile & 15u, tile >> 4) * 16.0;
  float sky = curve(max(0.0, float((b >> 18) & 15u) - (1.0 - light) * 8.0));
  float lamp = curve(float((b >> 22) & 15u));
  vec3 day = sky * mix(vec3(0.62, 0.72, 1.0), vec3(1.0), light);
  vec3 fire = lamp * vec3(1.0, 0.86, 0.66);
  float shade = float(b >> 26) / 63.0;
  tone = vec4((0.075 + 0.925 * max(day, fire)) * shade, 1.0);
  haze = smoothstep(reach * 0.55, reach, length(place.xz));
  gl_Position = view * vec4(place, 1.0);
}`;

// Everything else is a position, a spot in the atlas and a tint.
const LOOSE = `#version 300 es
precision highp float;
layout(location = 0) in vec3 place;
layout(location = 1) in uint look;
layout(location = 2) in vec4 tint;
uniform mat4 view;
uniform float reach;
out highp vec2 spot;
flat out highp vec2 corner;
out vec4 tone;
out float haze;
void main() {
  uint tile = look >> 10;
  spot = vec2(look & 31u, (look >> 5) & 31u);
  corner = vec2(tile & 15u, tile >> 4) * 16.0;
  tone = tint;
  haze = reach > 0.0 ? smoothstep(reach * 0.55, reach, length(place.xz)) : 0.0;
  gl_Position = view * vec4(place, 1.0);
}`;

type Program = { program: WebGLProgram; at: (name: string) => WebGLUniformLocation | null };

function build(gl: WebGL2RenderingContext, vertex: string): Program {
  const program = gl.createProgram();
  for (const [kind, source] of [
    [gl.VERTEX_SHADER, vertex],
    [gl.FRAGMENT_SHADER, FRAGMENT],
  ] as const) {
    const shader = gl.createShader(kind);
    if (!shader) throw new Error("no shader");
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS))
      throw new Error(gl.getShaderInfoLog(shader) ?? "shader");
    gl.attachShader(program, shader);
  }
  gl.linkProgram(program);
  const found = new Map<string, WebGLUniformLocation | null>();
  return {
    program,
    at(name) {
      let place = found.get(name);
      if (place === undefined) {
        place = gl.getUniformLocation(program, name);
        found.set(name, place);
      }
      return place;
    },
  };
}

/** Halves a picture. Clear pixels lend no colour, so leaves do not darken far away. */
function halve(source: Uint8Array, size: number): Uint8Array {
  const half = size / 2;
  const out = new Uint8Array(half * half * 4);
  for (let y = 0; y < half; y++) {
    for (let x = 0; x < half; x++) {
      const sum = [0, 0, 0, 0];
      for (const at of [0, 1, size, size + 1]) {
        const i = (y * 2 * size + x * 2 + at) * 4;
        const alpha = source[i + 3] ?? 0;
        for (let c = 0; c < 3; c++) sum[c] = (sum[c] ?? 0) + (source[i + c] ?? 0) * alpha;
        sum[3] = (sum[3] ?? 0) + alpha;
      }
      const total = sum[3] ?? 0;
      const o = (y * half + x) * 4;
      for (let c = 0; c < 3; c++) out[o + c] = total ? (sum[c] ?? 0) / total : 0;
      out[o + 3] = Math.min(255, (total / 4) * 1.25);
    }
  }
  return out;
}

type Mesh = {
  array: WebGLVertexArrayObject;
  buffer: WebGLBuffer;
  quads: number;
  x: number;
  z: number;
};

function readSave(): Uint32Array | undefined {
  try {
    const text = localStorage.getItem(SAVE);
    if (!text) return undefined;
    const bytes = Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
    return new Uint32Array(bytes.buffer);
  } catch {
    return undefined;
  }
}

function writeSave(words: Uint32Array): void {
  if (forgotten || !words.length) return;
  try {
    const bytes = new Uint8Array(words.slice().buffer);
    let text = "";
    for (let i = 0; i < bytes.length; i += 8192)
      text += String.fromCharCode(...bytes.subarray(i, i + 8192));
    localStorage.setItem(SAVE, btoa(text));
  } catch {
    // A full or forbidden store costs the visitor their world, not their game.
  }
}

let forgotten = false;

/** Throws the kept world away. The page has to load again before another is kept. */
export function forgetLand(): void {
  forgotten = true;
  try {
    localStorage.removeItem(SAVE);
  } catch {
    // Nothing was kept, then.
  }
}

// A mouse button is a bit; the page numbers them left, middle, right and the game left, right, middle.
const bit = (button: number) => (button === 0 ? 1 : button === 2 ? 2 : 4);

export const startLand: Start = async (canvas, url, { seed, onRest }) => {
  const context = canvas.getContext("webgl2", {
    antialias: false,
    powerPreference: "high-performance",
  });
  if (!context) throw new Error("no WebGL2");
  const gl = context;

  const kept = readSave();
  const guest = await loadGuest(url, kept?.[1] ?? seed);
  if (kept) {
    const words = new Uint32Array(kept.length + 1);
    words[0] = 1;
    words.set(kept, 1);
    guest.step(words, () => {});
  }
  const synth = new Synth();

  const land = build(gl, LAND);
  const loose = build(gl, LOOSE);
  const atlas = gl.createTexture();
  const indices = gl.createBuffer();
  let indexed = 0;
  const firm: Array<Mesh | undefined> = Array.from({ length: SLOTS });
  const wet: Array<Mesh | undefined> = Array.from({ length: SLOTS });

  /** Every shape is made of quads, so one list of indices serves them all. */
  function reserve(quads: number): void {
    if (quads <= indexed) return;
    indexed = Math.max(quads, indexed * 2, 8192);
    const list = new Uint32Array(indexed * 6);
    for (let q = 0, i = 0; q < indexed; q++) {
      for (const corner of [0, 1, 2, 0, 2, 3]) list[i++] = q * 4 + corner;
    }
    gl.bindVertexArray(null);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indices);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, list, gl.STATIC_DRAW);
  }

  const looseArray = gl.createVertexArray();
  const looseBuffer = gl.createBuffer();
  gl.bindVertexArray(looseArray);
  gl.bindBuffer(gl.ARRAY_BUFFER, looseBuffer);
  gl.enableVertexAttribArray(0);
  gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 20, 0);
  gl.enableVertexAttribArray(1);
  gl.vertexAttribIPointer(1, 1, gl.UNSIGNED_INT, 20, 12);
  gl.enableVertexAttribArray(2);
  gl.vertexAttribPointer(2, 4, gl.UNSIGNED_BYTE, true, 20, 16);
  gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indices);

  function keepMesh(store: Array<Mesh | undefined>, body: Uint32Array): void {
    const [slot = 0, x = 0, z = 0] = body;
    const words = body.subarray(3);
    let mesh = store[slot];
    if (!mesh) {
      if (!words.length) return;
      mesh = { array: gl.createVertexArray(), buffer: gl.createBuffer(), quads: 0, x, z };
      gl.bindVertexArray(mesh.array);
      gl.bindBuffer(gl.ARRAY_BUFFER, mesh.buffer);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribIPointer(0, 2, gl.UNSIGNED_INT, 8, 0);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indices);
      gl.bindVertexArray(null);
      store[slot] = mesh;
    }
    mesh.quads = words.length / 8;
    mesh.x = x;
    mesh.z = z;
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.buffer);
    gl.bufferData(gl.ARRAY_BUFFER, words, gl.STATIC_DRAW);
    reserve(mesh.quads);
  }

  function keepPictures(words: Uint32Array): void {
    gl.bindTexture(gl.TEXTURE_2D, atlas);
    let level = new Uint8Array(words.slice().buffer);
    // Four halvings take a tile of 16 pixels to a single one, and never mix two tiles.
    for (let n = 0, size = 256; n < 5; n++, size /= 2) {
      gl.texImage2D(gl.TEXTURE_2D, n, gl.RGBA, size, size, 0, gl.RGBA, gl.UNSIGNED_BYTE, level);
      level = halve(level, size) as Uint8Array<ArrayBuffer>;
    }
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 4);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST_MIPMAP_LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  }

  function drawLoose(words: Uint32Array, view: Float32Array, reach: number, cutoff: number): void {
    if (!words.length) return;
    const quads = words.length / 20;
    reserve(quads);
    gl.useProgram(loose.program);
    gl.uniformMatrix4fv(loose.at("view"), false, view);
    gl.uniform1f(loose.at("reach"), reach);
    gl.uniform1f(loose.at("cutoff"), cutoff);
    gl.bindVertexArray(looseArray);
    gl.bindBuffer(gl.ARRAY_BUFFER, looseBuffer);
    gl.bufferData(gl.ARRAY_BUFFER, words, gl.STREAM_DRAW);
    gl.drawElements(gl.TRIANGLES, quads * 6, gl.UNSIGNED_INT, 0);
  }

  function drawLand(
    store: Array<Mesh | undefined>,
    slots: Iterable<number>,
    eye: Float32Array,
  ): void {
    for (const slot of slots) {
      const mesh = store[slot];
      if (!mesh?.quads) continue;
      gl.uniform3f(
        land.at("origin"),
        mesh.x - (eye[0] ?? 0),
        -(eye[1] ?? 0),
        mesh.z - (eye[2] ?? 0),
      );
      gl.bindVertexArray(mesh.array);
      gl.drawElements(gl.TRIANGLES, mesh.quads * 6, gl.UNSIGNED_INT, 0);
    }
  }

  let wantsCapture = true;

  function draw(reply: Uint32Array<ArrayBuffer>): void {
    synth.play(reply[0] ?? 0);
    wantsCapture = reply[1] === 1;
    const head = new Float32Array(reply.buffer, reply.byteOffset, HEADER);
    const eye = head.subarray(2, 5);
    const mist = head.subarray(5, 8);
    const light = head[8] ?? 1;
    const reach = head[9] ?? 100;
    const view = head.subarray(16, 32);

    const parcels = new Map<number, Uint32Array>();
    for (let at = HEADER; at < reply.length;) {
      const kind = reply[at] ?? 0;
      const length = reply[at + 1] ?? 0;
      const body = reply.subarray(at + 2, at + 2 + length);
      if (kind === PICTURES) keepPictures(body);
      else if (kind === FIRM) keepMesh(firm, body);
      else if (kind === WET) keepMesh(wet, body);
      else if (kind === KEEPSAKE) writeSave(body);
      else parcels.set(kind, body);
      at += 2 + length;
    }
    const none = new Uint32Array();
    const visible = Array.from(parcels.get(VISIBLE) ?? none);

    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.clearColor(mist[0] ?? 0, mist[1] ?? 0, mist[2] ?? 0, 1);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.bindTexture(gl.TEXTURE_2D, atlas);
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE);
    for (const { program, at } of [land, loose]) {
      gl.useProgram(program);
      gl.uniform3fv(at("mist"), mist);
    }

    gl.enable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.CULL_FACE);
    drawLoose(parcels.get(SKY) ?? none, view, 0, 0.01);

    gl.enable(gl.DEPTH_TEST);
    gl.enable(gl.CULL_FACE);
    gl.disable(gl.BLEND);
    gl.useProgram(land.program);
    gl.uniformMatrix4fv(land.at("view"), false, view);
    gl.uniform1f(land.at("light"), light);
    gl.uniform1f(land.at("reach"), reach);
    gl.uniform1f(land.at("cutoff"), 0.5);
    drawLand(firm, visible, eye);

    gl.enable(gl.BLEND);
    gl.disable(gl.CULL_FACE);
    drawLoose(parcels.get(WORLD) ?? none, view, reach * 1.6, 0.1);
    // Water last, farthest first, so that what is under it shows through.
    gl.useProgram(land.program);
    gl.uniform1f(land.at("cutoff"), 0.01);
    drawLand(wet, visible.toReversed(), eye);

    gl.clear(gl.DEPTH_BUFFER_BIT);
    drawLoose(parcels.get(HAND) ?? none, view, 0, 0.1);
    gl.disable(gl.DEPTH_TEST);
    const { width, height } = canvas;
    // prettier-ignore
    const flat = new Float32Array([2 / width, 0, 0, 0, 0, -2 / height, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1]);
    drawLoose(parcels.get(FLAT) ?? none, flat, 0, 0.01);
  }

  // --- input ---

  const down = new Map<string, number>();
  let tapped = 0;
  let turn = 0;
  let tip = 0;
  let buttons = 0;
  let clicks = 0;
  let wheel = 0;
  let cursorX = 0;
  let cursorY = 0;
  let touching = false;
  let focused = false;
  let ratio = 1;

  const captured = () =>
    document.pointerLockElement === canvas || (touching && focused && wantsCapture);

  function capture(): void {
    if (touching || captured()) return;
    // A browser may refuse for a moment after Escape. The next click asks again.
    Promise.resolve(canvas.requestPointerLock()).catch(() => {});
  }

  const events = new AbortController();
  const { signal } = events;
  const on = <K extends keyof HTMLElementEventMap>(
    name: K,
    listener: (event: HTMLElementEventMap[K]) => void,
  ) => canvas.addEventListener(name, listener, { signal });

  const locate = (event: MouseEvent) => {
    const box = canvas.getBoundingClientRect();
    cursorX = (event.clientX - box.left) * ratio;
    cursorY = (event.clientY - box.top) * ratio;
  };

  let finger = -1;
  let fingerX = 0;
  let fingerY = 0;
  let longPress = 0;

  on("pointerdown", (event) => {
    synth.wake();
    canvas.focus();
    locate(event);
    event.preventDefault();
    if (event.pointerType === "touch") {
      touching = true;
      finger = event.pointerId;
      fingerX = event.clientX;
      fingerY = event.clientY;
      if (wantsCapture) tapped |= TOUCH;
      else {
        clearTimeout(longPress);
        longPress = window.setTimeout(() => {
          longPress = 0;
          clicks |= 2;
        }, LONG_MS);
      }
      return;
    }
    if (wantsCapture && !captured()) return capture();
    buttons |= bit(event.button);
    clicks |= bit(event.button);
    // Dying lets go of the pointer. The click that starts again takes it back.
    if (!wantsCapture) reclaim = true;
  });
  on("pointermove", (event) => {
    locate(event);
    if (event.pointerId === finger) {
      turn += (event.clientX - fingerX) * 0.007;
      tip += (event.clientY - fingerY) * 0.007;
      fingerX = event.clientX;
      fingerY = event.clientY;
    } else if (document.pointerLockElement === canvas) {
      // Browsers can report one huge jump while they take hold of the mouse.
      if (Math.hypot(event.movementX, event.movementY) > 400) return;
      turn += event.movementX * 0.0024;
      tip += event.movementY * 0.0024;
    }
  });
  const release = (event: PointerEvent) => {
    if (event.pointerId === finger) {
      finger = -1;
      if (!longPress) return;
      clearTimeout(longPress);
      longPress = 0;
      clicks |= 1;
    } else buttons &= ~bit(event.button);
  };
  on("pointerup", release);
  on("pointercancel", release);
  // Pressing a second mouse button arrives as a move, so take the state from the mouse events too.
  on("mousedown", (event) => {
    if (captured() && !(buttons & bit(event.button))) {
      buttons |= bit(event.button);
      clicks |= bit(event.button);
    }
  });
  on("mouseup", (event) => {
    buttons &= ~bit(event.button);
  });
  on("contextmenu", (event) => event.preventDefault());
  canvas.addEventListener(
    "wheel",
    (event) => {
      if (!captured()) return;
      event.preventDefault();
      wheel = Math.sign(event.deltaY);
    },
    { signal, passive: false },
  );
  let reclaim = false;
  on("keydown", (event) => {
    if (event.code === "Escape" && !wantsCapture) {
      tapped |= KEYS.KeyE ?? 0;
      return;
    }
    const key = KEYS[event.code];
    if (!key || event.ctrlKey || event.metaKey || event.altKey) return;
    event.preventDefault();
    synth.wake();
    if (!event.repeat) tapped |= key;
    down.set(event.code, key);
    if (event.code === "KeyE") reclaim = true;
  });
  on("keyup", (event) => {
    down.delete(event.code);
  });
  on("focus", () => {
    focused = true;
  });
  on("blur", () => {
    focused = false;
    down.clear();
    buttons = 0;
  });
  canvas.addEventListener(
    "pad",
    (event) => {
      const { button, held } = (event as CustomEvent<{ button: number; held: boolean }>).detail;
      touching = true;
      synth.wake();
      // Two buttons of the touch pad stand for the mouse's.
      const mouse = button >> 24;
      if (mouse) {
        if (held) clicks |= mouse;
        buttons = held ? buttons | mouse : buttons & ~mouse;
      } else if (held) {
        tapped |= button;
        down.set(`pad${button}`, button);
      } else down.delete(`pad${button}`);
    },
    { signal },
  );

  // --- frames ---

  const packet = new Uint32Array(14);
  const numbers = new Float32Array(packet.buffer);
  // The game hands over a copy every few seconds. This one is for the last of them.
  const keep = () => guest.step(new Uint32Array([2]), writeSave);
  window.addEventListener("pagehide", keep, { signal });
  document.addEventListener("visibilitychange", () => document.hidden && keep(), { signal });

  let running = false;
  let resting = true;
  let frame = 0;
  let last = 0;

  function layout(): void {
    const box = canvas.getBoundingClientRect();
    if (box.width < 1 || box.height < 1) return;
    // Sharp, but never more pixels than an ordinary graphics chip can fill.
    const fair = Math.sqrt(2_800_000 / (box.width * box.height));
    ratio = Math.min(window.devicePixelRatio || 1, fair);
    const width = Math.round(box.width * ratio);
    const height = Math.round(box.height * ratio);
    if (width !== canvas.width || height !== canvas.height) {
      canvas.width = width;
      canvas.height = height;
    }
  }

  function step(seconds: number): void {
    layout();
    let held = tapped;
    for (const key of down.values()) held |= key;
    numbers[1] = seconds;
    packet[2] = held;
    packet[3] = tapped;
    numbers[4] = turn;
    numbers[5] = tip;
    // A tap can be over before a frame has seen it.
    packet[6] = buttons | clicks;
    packet[7] = clicks;
    numbers[8] = wheel;
    numbers[9] = cursorX;
    numbers[10] = cursorY;
    numbers[11] = canvas.width;
    numbers[12] = canvas.height;
    packet[13] = captured() ? 1 : 0;
    tapped = 0;
    clicks = 0;
    turn = 0;
    tip = 0;
    wheel = 0;
    guest.step(packet, draw);
    if (!wantsCapture && document.pointerLockElement === canvas) document.exitPointerLock();
    if (wantsCapture && reclaim) {
      reclaim = false;
      capture();
    } else if (!wantsCapture) reclaim = false;
  }

  function tick(now: number): void {
    if (!running) return;
    const seconds = Math.min((now - last) / 1000, 0.05);
    last = now;
    step(seconds);
    // Escape lets go of the mouse, and the game waits until somebody takes it back.
    // It waits as well when somebody turns to another part of the page.
    const waiting = !focused || (wantsCapture && !captured());
    if (waiting !== resting) onRest?.((resting = waiting));
    frame = requestAnimationFrame(tick);
  }

  return {
    play() {
      synth.wake();
      canvas.focus({ preventScroll: true });
      // A phone has no mouse to take hold of: a finger looks around instead.
      if (matchMedia("(pointer: coarse)").matches) touching = true;
      else capture();
    },
    setRunning(next) {
      if (running === next) return;
      running = next;
      if (running) {
        last = performance.now();
        frame = requestAnimationFrame(tick);
      } else cancelAnimationFrame(frame);
    },
    setMuted(muted) {
      synth.muted = muted;
    },
    dispose() {
      running = false;
      cancelAnimationFrame(frame);
      clearTimeout(longPress);
      keep();
      events.abort();
      if (document.pointerLockElement === canvas) document.exitPointerLock();
      synth.dispose();
      gl.getExtension("WEBGL_lose_context")?.loseContext();
    },
  };
};
