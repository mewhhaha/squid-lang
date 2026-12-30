import type { PadSignal } from "./drive/thumb";
import type { Reduced } from "./drive/distance";
import { cabinRanges, elements, lensBounds, tyreRanges } from "./drive/elements";
import { catchment, LENGTH, WIDTH } from "./drive/projection";
import { apertures, SIDE_HEIGHT, SIDE_WIDTH } from "./drive/aperture";
import aperture from "./drive/shaders/aperture.glsl?raw";
import bounce from "./drive/shaders/bounce.frag?raw";
import ridgeVertex from "./drive/shaders/ridge.vert?raw";
import ridgeFragment from "./drive/shaders/ridge.frag?raw";
import streamVertex from "./drive/shaders/stream.vert?raw";
import streamFragment from "./drive/shaders/stream.frag?raw";
import impactVertex from "./drive/shaders/impact.vert?raw";
import impactFragment from "./drive/shaders/impact.frag?raw";
import streakVertex from "./drive/shaders/streak.vert?raw";
import streakFragment from "./drive/shaders/streak.frag?raw";
import beadVertex from "./drive/shaders/bead.vert?raw";
import beadFragment from "./drive/shaders/bead.frag?raw";
import {
  cross,
  dot,
  unitLong,
  reflectedView,
  beamTile,
  beamView,
  placeLamps,
  workTile,
  workView,
  roadNormal,
  tyreFootprints,
  probePlane,
  captureFace,
  FRAME_FLOATS,
  REVERSE,
  CLEAR_LENS,
  LIFT,
  STOP_LENS,
  RETRACTORS,
  FOOTPRINT_WORDS,
  glassView,
  onGlass,
  paneArea,
  ghostOpacity,
  GHOST_DATA,
  TREADS,
  TYRE_FLOATS,
  BLADES,
  GRIPS,
  GAZE,
  PEDALS,
  SHOES,
  FLAPS,
  FOLDS,
  SIGHT,
  AIRFLOW,
  REAR_WIPERS,
  FRONT_WIPERS,
  LINKAGE_WORDS,
  PANEL_WORDS,
  CONDITION_WORDS,
  DRIVER_WORDS,
  rememberDrivers,
  breathing,
  FRAMES_PER_CAR,
  POSE_STRIDE,
  type V3,
} from "./drive/view";
import { bounds, type Bounds, Frustum, shiftLens } from "./drive/frustum";
import {
  NEAR,
  PhotoCamera,
  subjectDepth,
  type PhotoAction,
  type FocusTarget,
  type Subject,
} from "./drive/photograph";
import { through, type Exposure } from "./drive/pupil";
import { Speaker } from "./drive/mixer";
import { loadGuest, type Start, type Arrival, type RoadStatus } from "./guest";
import ao from "./drive/shaders/ao.frag?raw";
import blur from "./drive/shaders/blur.frag?raw";
import common from "./drive/shaders/common.glsl?raw";
import down from "./drive/shaders/down.frag?raw";
import flatFragment from "./drive/shaders/flat.frag?raw";
import flatVertex from "./drive/shaders/flat.vert?raw";
import arrival from "./drive/shaders/arrival.glsl?raw";
import reboundVertex from "./drive/shaders/rebound.vert?raw";
import rainfall from "./drive/shaders/rainfall.glsl?raw";
import fallVertex from "./drive/shaders/fall.vert?raw";
import fallFragment from "./drive/shaders/fall.frag?raw";
import beamVertex from "./drive/shaders/beam.vert?raw";
import beamFragment from "./drive/shaders/beam.frag?raw";
import lampVertex from "./drive/shaders/lamp.vert?raw";
import lampFragment from "./drive/shaders/lamp.frag?raw";
import lattice from "./drive/shaders/lattice.glsl?raw";
import panelMount from "./drive/shaders/panel.glsl?raw";
import probe from "./drive/shaders/probe.glsl?raw";
import illumination from "./drive/shaders/light.frag?raw";
import meter from "./drive/shaders/meter.frag?raw";
import mist from "./drive/shaders/mist.frag?raw";
import sheetFragment from "./drive/shaders/sheet.frag?raw";
import jetVertex from "./drive/shaders/jet.vert?raw";
import jetFragment from "./drive/shaders/jet.frag?raw";
import sheetVertex from "./drive/shaders/sheet.vert?raw";
import aerosolVertex from "./drive/shaders/aerosol.vert?raw";
import aerosolFragment from "./drive/shaders/aerosol.frag?raw";
import puffFragment from "./drive/shaders/puff.frag?raw";
import puffVertex from "./drive/shaders/puff.vert?raw";
import fallenVertex from "./drive/shaders/fallen.vert?raw";
import fallenFragment from "./drive/shaders/fallen.frag?raw";
import gravelVertex from "./drive/shaders/gravel.vert?raw";
import gravelFragment from "./drive/shaders/gravel.frag?raw";
import pressureVertex from "./drive/shaders/pressure.vert?raw";
import pressureFragment from "./drive/shaders/pressure.frag?raw";
import ripples from "./drive/shaders/ripples.frag?raw";
import lightVertex from "./drive/shaders/light.vert?raw";
import screen from "./drive/shaders/screen.vert?raw";
import steering from "./drive/shaders/steering.glsl?raw";
import scuttleVertex from "./drive/shaders/scuttle.vert?raw";
import scuttleFragment from "./drive/shaders/scuttle.frag?raw";
import cabinMesh from "./drive/shaders/cabin.vert?raw";
import delineators from "./drive/shaders/marker.glsl?raw";
import registration from "./drive/shaders/registration.glsl?raw";
import lampOptics from "./drive/shaders/lamps.glsl?raw";
import splashes from "./drive/shaders/splatter.glsl?raw";
import wetPaint from "./drive/shaders/coat.glsl?raw";
import dropOptics from "./drive/shaders/drop.glsl?raw";
import driverDoor from "./drive/shaders/side.frag?raw";
import wetPane from "./drive/shaders/pane.glsl?raw";
import cabinSurface from "./drive/shaders/cabin.frag?raw";
import waterSurface from "./drive/shaders/sheet.glsl?raw";
import cockpit from "./drive/shaders/cockpit.glsl?raw";
import shield from "./drive/shaders/shield.glsl?raw";
import show from "./drive/shaders/show.frag?raw";
import skidFragment from "./drive/shaders/skid.frag?raw";
import skidVertex from "./drive/shaders/skid.vert?raw";
import sky from "./drive/shaders/sky.frag?raw";
import solid from "./drive/shaders/solid.vert?raw";
import ghostVertex from "./drive/shaders/ghost.vert?raw";
import ghostFragment from "./drive/shaders/ghost.frag?raw";
import compareFragment from "./drive/shaders/compare.frag?raw";
import twigVertex from "./drive/shaders/twig.vert?raw";
import twigFragment from "./drive/shaders/twig.frag?raw";
import bodySurface from "./drive/shaders/surface.frag?raw";
import visor from "./drive/shaders/visor.glsl?raw";
import textile from "./drive/shaders/textile.glsl?raw";
import taa from "./drive/shaders/taa.frag?raw";
import windowSurface from "./drive/shaders/window.frag?raw";
import up from "./drive/shaders/up.frag?raw";

// The page's half of Apex Ink. The Squid program says what there is and where;
// this file hands it to the graphics card and lights it: what each pixel is
// made of first, then the sun with its shadows, the sky, reflections, haze and
// what a camera does to a picture. The parcels are listed in drive/main.sq.

const MESH = 1;
const PICTURE = 2;
const HERD = 3;
const DRAWS = 4;
const MODELS = 5;
const PUFFS = 6;
const SKIDS = 7;
const FLAT = 8;
const VOICE = 9;
const INSTRUMENTS = 10;
const LIGHTS = 11;
const CUES = 12;
const STRIKES = 27;
const MARKS = 28;
const MARK_LIMIT = 40;
const DROPS = 13;
const CONDITION = 14;
const MOTOR = 15;
const FILM = 16;
const PRESSURE = 17;
const SHEETS = 18;
const IMPACTS = 19;
const STREAMS = 20;
const RIDGES = 24;
const SECTIONS = 25;
const SPLIT = 26;
const DESCENT = 29;
const REFERENCE = 30;
const LEAVES = 31;
const JETS = 32;
const AEROSOL = 33;
const REAR_BEADS = 34;
const REAR_RIDGES = 35;
const REAR_TRAILS = 36;
const REAR_RUNS = 37;
const REAR_CROWNS = 38;
const POSTS = 39;
const WORK_LIGHTS = 21;
const TIMES = 22;
const GRAVEL = 23;
const TUFT = 262;
const PATCHES = 700;
const TREE_CAPTURE = -1; // outside the unsigned IDs sent by the race
const SHELL = 272;
const STEERING = 269;
const PANEL = 270;
const CLUSTER = 540;
const HUB = 546;
const TRABANT_DRUM = 562;
const BOLLARDS = 583;
const MIRRORS = 571;
const SURROUND = 585;
const OCCUPANT = 577;
const HELMET = 578;

const HEADER = 40;
// Icosahedron topology. Each instance has its own shape and tumble,
// but transforms just twelve shared corners in gravel.vert.
const STONE = new Uint8Array([
  0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11, 1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
  3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9, 4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1,
]);
// The first quad carries the parent. Eight more resolve the grains
// peeling out of a young tyre plume. All nine share one instance.
const FLECKS = new Uint8Array(9 * 6);
for (let i = 0; i < FLECKS.length / 6; i++) {
  const v = 4 * i;
  FLECKS.set([v, v + 1, v + 2, v + 2, v + 1, v + 3], 6 * i);
}
// Fold each side of a leaf separately. Adjacent patches share the
// vertices down the midrib, so the two halves always stay together.
const BLADE = new Uint8Array(4 * 6 * 6);
for (let row = 0; row < 6; row++) {
  for (let col = 0; col < 4; col++) {
    const i = row * 5 + col;
    BLADE.set([i, i + 1, i + 5, i + 5, i + 1, i + 6], 6 * (4 * row + col));
  }
}
const NONE = 0xffffffff;
const SEEN = 1;
const SHADOW = [2, 4, 8];
const MIRRORED = 16;
const HEADLIGHT = 32;
const GLAZING = 64;
const REFLECTED = 128;
const DOORS = 256;

const RINGS = [11, 42, 136];
const BEAM_SLOTS = [0, 1, 2, 3, 4, 5];

// Layer order is shared with surface.frag. Pack colour and relief in one
// array so the material pass stays inside WebGL 2's sampler limit.
const MATERIALS = [
  "gravel",
  "gravel-relief",
  "loam",
  "loam-relief",
  "bark",
  "bark-relief",
  "lichen",
  "lichen-relief",
  "needles",
  "fern",
  "grass",
  "sprig",
  "birch",
  "numerals",
  "fibres",
  "cherry",
].map((name) => new URL(`./drive/materials/${name}.webp`, import.meta.url).href);

// Every sampler has a place of its own, so textures are bound once.
const UNITS = [
  "grain",
  "spatter",
  "clouds",
  "materials",
  "panorama",
  "letters",
  "signs",
  "chart",
  "tree_tint",
  "tree_face",
  "heaven",
  "mirror",
  "depths",
  "tints",
  "faces",
  "opens",
  "past",
  "shadows",
  "shadow_depths",
  "fresh",
  "mist",
  "drift",
  "sharp",
  "from",
  "bright",
  "glow_map",
  "metered",
  "instruments",
  "droplets",
  "rearview",
  "cabin_depth",
  "ripples",
] as const;
type Unit = (typeof UNITS)[number];
const unit = (name: Unit) => UNITS.indexOf(name);

const LOWER = 262144;
const RAISE = 524288;
const MANUAL = 1048576;
const ASSISTS = 2097152;
const CLASS = 4194304;
const SCHOOL = 8388608;
const EVENT = 16777216;
const CLUTCH = 33554432;
const WASH = 67108864;
const GLANCE = 134217728;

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
  KeyC: 32,
  Enter: 64,
  KeyR: 128,
  KeyH: 256,
  KeyN: 512,
  KeyG: 1024,
  KeyV: 2048,
  Digit1: 4096,
  Digit2: 8192,
  Digit3: 16384,
  Digit4: 32768,
  Digit5: 65536,
  Digit6: 131072,
  KeyQ: LOWER,
  KeyE: RAISE,
  KeyM: MANUAL,
  KeyT: ASSISTS,
  KeyB: CLASS,
  KeyF: SCHOOL,
  KeyX: EVENT,
  ShiftLeft: CLUTCH,
  ShiftRight: CLUTCH,
  KeyZ: CLUTCH,
  KeyJ: WASH,
  KeyL: GLANCE,
};

// --- Four by four matrices, column after column ---

type Matrix = Float64Array;

function times(a: Matrix, b: Matrix): Matrix {
  const out = new Float64Array(16);
  for (let c = 0; c < 4; c++)
    for (let r = 0; r < 4; r++) {
      let sum = 0;
      for (let k = 0; k < 4; k++) sum += (a[k * 4 + r] ?? 0) * (b[c * 4 + k] ?? 0);
      out[c * 4 + r] = sum;
    }
  return out;
}

function inverse(m: Matrix): Matrix {
  const a = Array.from({ length: 4 }, (_, r) => [
    ...Array.from({ length: 4 }, (__, c) => m[c * 4 + r] ?? 0),
    ...Array.from({ length: 4 }, (__, c) => (c === r ? 1 : 0)),
  ]);
  for (let i = 0; i < 4; i++) {
    let best = i;
    for (let r = i + 1; r < 4; r++)
      if (Math.abs(a[r]?.[i] ?? 0) > Math.abs(a[best]?.[i] ?? 0)) best = r;
    const row = a[best] ?? [];
    a[best] = a[i] ?? [];
    a[i] = row;
    const pivot = row[i] || 1e-12;
    for (let c = 0; c < 8; c++) row[c] = (row[c] ?? 0) / pivot;
    a.forEach((other, r) => {
      if (r === i) return;
      const by = other[i] ?? 0;
      for (let c = 0; c < 8; c++) other[c] = (other[c] ?? 0) - by * (row[c] ?? 0);
    });
  }
  const out = new Float64Array(16);
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) out[c * 4 + r] = a[r]?.[c + 4] ?? 0;
  return out;
}

const FAR = 24000;
const focusDistance = (z: number) => NEAR / (NEAR / FAR + z * (1 - NEAR / FAR));

/** A lens at the origin that looks against `back`. */
function lensOf(
  right: V3,
  upward: V3,
  back: V3,
  wide: number,
  high: number,
  nudge = [0, 0],
): Matrix {
  const look = new Float64Array(16);
  [right, upward, back].forEach((axis, r) =>
    axis.forEach((value, c) => {
      look[c * 4 + r] = value;
    }),
  );
  look[15] = 1;
  const lens = new Float64Array(16);
  lens[0] = 1 / wide;
  lens[5] = 1 / high;
  lens[8] = nudge[0] ?? 0;
  lens[9] = nudge[1] ?? 0;
  lens[10] = (FAR + NEAR) / (NEAR - FAR);
  lens[11] = -1;
  lens[14] = (2 * FAR * NEAR) / (NEAR - FAR);
  return times(lens, look);
}

// The six sides of a cube, by how a graphics card lays them out: which way
// the picture's right, its top and its middle point.
const SIDES: Array<[V3, V3, V3]> = [
  [
    [0, 0, -1],
    [0, -1, 0],
    [1, 0, 0],
  ],
  [
    [0, 0, 1],
    [0, -1, 0],
    [-1, 0, 0],
  ],
  [
    [1, 0, 0],
    [0, 0, 1],
    [0, 1, 0],
  ],
  [
    [1, 0, 0],
    [0, 0, -1],
    [0, -1, 0],
  ],
  [
    [1, 0, 0],
    [0, -1, 0],
    [0, 0, 1],
  ],
  [
    [-1, 0, 0],
    [0, -1, 0],
    [0, 0, -1],
  ],
];

const halton = (index: number, base: number) => {
  let f = 1;
  let r = 0;
  for (let i = index; i > 0; i = Math.floor(i / base)) {
    f /= base;
    r += f * (i % base);
  }
  return r;
};

/** One of the three colours in a word, the way light adds up. */
const channel = (word: number, shift: number) => (((word >>> shift) & 255) / 255) ** 2.2;

type Program = { program: WebGLProgram; at: (name: string) => WebGLUniformLocation | null };
type Mesh = {
  bounds: Bounds;
  buffer: WebGLBuffer;
  corners: WebGLBuffer;
  indexType: number;
  bonnet: number;
  tread?: ReturnType<typeof tyreRanges>;
  cabin?: ReturnType<typeof cabinRanges>;
  distant?: { error: number; mesh: Mesh };
  count: number;
  arrays: Map<number, WebGLVertexArrayObject>;
};
type Herd = { buffer: WebGLBuffer; count: number; size: number };
type Draw = {
  program: number;
  mesh: number;
  herd: number;
  model: number;
  passes: number;
  coat: number;
  badge: number;
  brake: number;
};
type Target = { frame: WebGLFramebuffer; textures: WebGLTexture[]; width: number; height: number };

const cabinVertex = panelMount + steering + cabinMesh;
const surface = textile + visor + bodySurface;
const trackSurface = wetPane + surface + delineators;
const carSurface = wetPane + arrival + wetPaint + splashes + lampOptics + surface + registration;
const crewSurface = aperture + panelMount + shield + carSurface;
const fall = rainfall + fallVertex;
const rebound = rainfall + arrival + reboundVertex;
const light = lattice + probe + illumination;
const cabinFragment = lattice + aperture + wetPane + textile + cabinSurface;
const cabinLight = lattice + aperture + bounce;
const doorFragment = wetPane + dropOptics + driverDoor;
const windowFragment = waterSurface + wetPane + probe + windowSurface;
const viewFragment = waterSurface + dropOptics + cockpit + "\n" + show;
const glassFragment = "#define GLASS_SAMPLE\n" + viewFragment;
const carVertex = panelMount + steering + solid;

// Isolate the bonnet cutout. The undisturbed opaque surfaces can then
// use early depth rejection before any of the material samples.
const KINDS = ["", "STAND LEAF", "STAND FAR", "STAND GRASS", "CAR", "CAR BONNET", "CAR AXLES"];
const AXLES = 6;

// Number of vec4 attributes per vertex or instance in a loose buffer.
function piecesOf(name: string): number {
  if (name === "fallen") return 6;
  if (name === "flat" || name === "instruments" || name === "sheets") return 4;
  if (name === "puffs" || name === "gravel" || name === "jets" || name === "aerosol") return 3;
  return 2;
}

/** Everything that talks to the graphics card. */
class Painter {
  enclosed = false;
  #gl: WebGL2RenderingContext;
  #frustum = new Frustum();
  #weak: boolean;
  #shadowSize: number;
  #mirrorSize: number;
  #programs = new Map<string, Program>();
  #meshes = new Map<number, Mesh>();
  #work?: Worker;
  #focal = 1;
  // The same car can need a fine suit and a coarser helmet.
  #reduced = new Uint8Array(6 * 3);
  #tread = new Uint8Array(6 * 4);
  #herds = new Map<number, Herd>();
  #coverPatches = new Map<number, Float32Array>();
  #plants = new Float32Array(0);
  #block: WebGLBuffer;
  #blockData = new Float32Array(FRAME_FLOATS);
  #mounts = this.#blockData.subarray(412, 436);
  #reverse = this.#blockData.subarray(REVERSE, CLEAR_LENS);
  #clearLens = this.#blockData.subarray(CLEAR_LENS, LIFT);
  #stopLens = this.#blockData.subarray(STOP_LENS, FRAME_FLOATS);
  #models = new Float32Array();
  #posts = new Float32Array();
  #best = new Float32Array(GHOST_DATA + FRAMES_PER_CAR * 12);
  #reference?: Target;
  #condition = new Float32Array(CONDITION_WORDS);
  #marks = new Float32Array(6 + 6 * 12 * MARK_LIMIT);
  #markStart = new Uint32Array(6);
  #lastPanels = new Float32Array(6 * PANEL_WORDS);
  #breaths = new Float32Array(6);
  #lastDrivers = new Float32Array(DRIVER_WORDS * 6);
  #footprints = new Float32Array(FOOTPRINT_WORDS * 6);
  #roadUp = new Float32Array(6 * 6);
  #seat = 1;
  #rearCentres = new Float32Array(6 * 2);
  #limiter = 7600;
  #rpm = 0;
  #chassis = 0;
  #draws: Draw[] = [];
  #sections = new Map<
    number,
    { start: number; count: number; exterior: number; end: number; sill: number }
  >();
  #lenses = new Map<number, ReturnType<typeof lensBounds>>();
  #lampPairs = new Float32Array(4 * 6);
  #lightSize = new Float32Array(4 * 6);
  #empty: WebGLVertexArrayObject;
  #panorama: WebGLTexture | null = null;
  #heaven: WebGLTexture;
  #heavenSize: number;
  #mirror: WebGLTexture;
  #mirrorFrame: WebGLFramebuffer;
  #mirrorSide = 0;
  #mirrorAt: V3 = [0, 0, 0];
  #mirrorDone = 0;
  #shadowFrames: WebGLFramebuffer[] = [];
  #shadowCentres: V3[] = [];
  #lastLighting = new Float32Array(72);
  #lastSkyTime = -1;
  #glow = new Float32Array(36);
  #gbuffer: Target | undefined;
  #paint: Target | undefined;
  #open: Target | undefined;
  #lit: Target | undefined;
  #air: Target | undefined;
  #pasts: Target[] = [];
  #sharp: Target | undefined;
  #exits: Array<ReturnType<typeof paneArea>> = [];
  #meters: [Target, Target];
  #autofocus: Target;
  #displays: Target;
  #droplets: Target;
  #backlight: Target | null;
  #wetRear = false;
  #wetFront = false;
  #pressure: Target;
  #reflections: Target;
  #roadViews = new Float32Array(16 * 6);
  #roadOffsets = new Float32Array(3 * 6);
  #waves: [Target, Target];
  #waterX = 0;
  #waterZ = 0;
  #waterStep = 0;
  #waterTime = -1;
  #wetFor = 0;
  #rearview: Target;
  #cabinDepth: Target;
  #windows = new Map<number, ReturnType<typeof apertures>>();
  #panels = new Map<number, WebGLTexture>();
  #volume: Target;
  #reveal: WebGLTexture;
  #litCar = -1;
  #crew = 0;
  #liveDials = false;
  #focusSample = false;
  #glass = new Float32Array(3);
  #glassMap = new Float32Array(9);
  #centreMap = new Float32Array(9);
  #toGlass = 0;
  #glassBasis = new Float32Array(9);
  #bloom: Target[] = [];
  #width = 0;
  #height = 0;
  #frame = 0;
  #before: { lens: Matrix; eye: V3 } | undefined;
  #loose = new Map<
    string,
    { array: WebGLVertexArrayObject; buffer: WebGLBuffer; count: number; indices: number }
  >();
  #skySteps: Array<() => void> = [];
  #skyTotal = 0;

  get economy(): boolean {
    return this.#weak;
  }

  constructor(gl: WebGL2RenderingContext) {
    this.#gl = gl;
    if (!gl.getExtension("EXT_color_buffer_float")) throw new Error("no float pictures");
    gl.getExtension("OES_texture_float_linear");
    const info = gl.getExtension("WEBGL_debug_renderer_info");
    const card = String(gl.getParameter(info ? info.UNMASKED_RENDERER_WEBGL : gl.RENDERER));
    const memory = (navigator as Navigator & { deviceMemory?: number }).deviceMemory;
    this.#weak =
      /swiftshader|llvmpipe|software/i.test(card) ||
      (navigator.maxTouchPoints > 0 && memory !== undefined && memory <= 4);
    this.#blockData.set([1, 0, 1, 1], 284);
    this.#block = gl.createBuffer();
    gl.bindBuffer(gl.UNIFORM_BUFFER, this.#block);
    gl.bufferData(gl.UNIFORM_BUFFER, this.#blockData.byteLength, gl.DYNAMIC_DRAW);
    gl.bindBufferBase(gl.UNIFORM_BUFFER, 0, this.#block);
    this.#empty = gl.createVertexArray();
    this.#shadowSize = this.#weak ? 512 : 2048;
    this.#mirrorSize = this.#weak ? 128 : 512;
    this.#heavenSize = this.#weak ? 256 : 512;
    this.#heaven = this.#cube("heaven", this.#heavenSize);
    this.#mirror = this.#cube("mirror", this.#mirrorSize);
    this.#mirrorFrame = gl.createFramebuffer();
    const depth = gl.createRenderbuffer();
    gl.bindRenderbuffer(gl.RENDERBUFFER, depth);
    gl.renderbufferStorage(
      gl.RENDERBUFFER,
      gl.DEPTH_COMPONENT24,
      this.#mirrorSize,
      this.#mirrorSize,
    );
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.#mirrorFrame);
    gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth);
    this.#makeShadows();
    const mirrorHeight = this.#weak ? 96 : 192;
    this.#rearview = this.#target(
      5 * mirrorHeight,
      mirrorHeight,
      [gl.RGBA16F, gl.DEPTH_COMPONENT24],
      true,
      6,
    );
    this.#bind("rearview", this.#rearview.textures[0] as WebGLTexture);
    const tile = this.#weak ? 256 : 512;
    this.#volume = this.#lattice(this.#weak ? 8 : 16);
    this.#reveal = gl.createTexture();
    this.#cabinDepth = this.#target(3 * tile, tile, [gl.DEPTH_COMPONENT24]);
    this.#bind("cabin_depth", this.#cabinDepth.textures[0] as WebGLTexture);
    this.#pressure = this.#target(tile, tile, [gl.RG8], false);
    const pane = this.#weak ? 128 : 256;
    this.#reflections = this.#target(
      pane * 3,
      pane * 1.25,
      [gl.RGBA16F, gl.DEPTH_COMPONENT24],
      true,
      5,
    );
    this.#waves = [this.#target(tile, tile, [gl.RGBA16F]), this.#target(tile, tile, [gl.RGBA16F])];
    this.#droplets = this.#target(1920, 1024, [gl.RG8]);
    // The long liftback window spans more than a metre in the
    // direction of flow. Keep the same millimetre pitch on both panes.
    this.#backlight = this.#weak ? null : this.#target(1600, 1280, [gl.RG8]);
    this.#bind("droplets", this.#droplets.textures[0] as WebGLTexture);
    this.#displays = this.#target(1024, 256, [gl.RGBA8], true, 6);
    // A half-float average can stop changing while a small exposure
    // adjustment still has many frames to run.
    this.#meters = [this.#target(1, 1, [gl.R32F], false), this.#target(1, 1, [gl.R32F], false)];
    this.#autofocus = this.#target(128, 80, [gl.RG16F], false);
    for (const [name, strides] of [
      ["puffs", 1],
      ["gravel", 1],
      ["fallen", 1],
      ["rear-drops", 1],
      ["rear-ridges", 1],
      ["rear-film", 1],
      ["rear-streams", 1],
      ["rear-impacts", 1],
      ["drops", 1],
      ["film", 1],
      ["impacts", 1],
      ["streams", 1],
      ["ridges", 1],
      ["pressure", 1],
      ["sheets", 1],
      ["jets", 1],
      ["aerosol", 1],
      ["skids", 0],
      ["flat", 1],
      ["instruments", 1],
    ] as const) {
      const array = gl.createVertexArray();
      const buffer = gl.createBuffer();
      gl.bindVertexArray(array);
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      const pieces = piecesOf(name);
      for (let i = 0; i < pieces; i++) {
        gl.enableVertexAttribArray(i);
        gl.vertexAttribPointer(i, 4, gl.FLOAT, false, pieces * 16, i * 16);
        gl.vertexAttribDivisor(i, strides);
      }
      const faces =
        name === "gravel"
          ? STONE
          : name === "fallen"
            ? BLADE
            : name === "puffs" && !this.#weak
              ? FLECKS
              : null;
      if (faces) {
        gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer());
        gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, faces, gl.STATIC_DRAW);
      }
      this.#loose.set(name, { array, buffer, count: 0, indices: faces?.length ?? 0 });
    }
    gl.bindVertexArray(null);
  }

  // --- Making things ---

  #program(name: string, vertex: string, fragment: string, defines = ""): Program {
    const found = this.#programs.get(name);
    if (found) return found;
    const gl = this.#gl;
    const program = gl.createProgram();
    const head = `#version 300 es\n${this.#weak ? "#define LOW_COST\n" : ""}${defines
      .split(" ")
      .filter(Boolean)
      .map((word) => `#define ${word}\n`)
      .join("")}${common}`;
    const shaders = [
      [gl.VERTEX_SHADER, vertex],
      [gl.FRAGMENT_SHADER, fragment],
    ] as const;
    const made = shaders.map(([kind, source]) => {
      const shader = gl.createShader(kind);
      if (!shader) throw new Error("no shader");
      gl.shaderSource(shader, `${head}\n${source}`);
      gl.compileShader(shader);
      gl.attachShader(program, shader);
      return shader;
    });
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      const why = made.map((shader) => gl.getShaderInfoLog(shader) ?? "").join("\n");
      throw new Error(`${name}: ${gl.getProgramInfoLog(program) ?? ""}\n${why}`);
    }
    const block = gl.getUniformBlockIndex(program, "Frame");
    if (block !== gl.INVALID_INDEX) gl.uniformBlockBinding(program, block, 0);
    const places = new Map<string, WebGLUniformLocation | null>();
    const out: Program = {
      program,
      at(uniform) {
        let place = places.get(uniform);
        if (place === undefined) {
          place = gl.getUniformLocation(program, uniform);
          places.set(uniform, place);
        }
        return place;
      },
    };
    gl.useProgram(program);
    UNITS.forEach((sampler, index) => {
      const place = out.at(sampler);
      if (place) gl.uniform1i(place, index);
    });
    this.#programs.set(name, out);
    return out;
  }

  #bind(name: Unit, texture: WebGLTexture, kind: number = this.#gl.TEXTURE_2D): void {
    this.#gl.activeTexture(this.#gl.TEXTURE0 + unit(name));
    this.#gl.bindTexture(kind, texture);
  }

  #cube(name: Unit, size: number): WebGLTexture {
    const gl = this.#gl;
    const texture = gl.createTexture();
    this.#bind(name, texture, gl.TEXTURE_CUBE_MAP);
    gl.texStorage2D(gl.TEXTURE_CUBE_MAP, Math.log2(size) + 1, gl.RGBA16F, size, size);
    gl.texParameteri(gl.TEXTURE_CUBE_MAP, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    gl.texParameteri(gl.TEXTURE_CUBE_MAP, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    return texture;
  }

  #target(width: number, height: number, formats: number[], smooth = true, levels = 1): Target {
    const gl = this.#gl;
    const frame = gl.createFramebuffer();
    gl.activeTexture(gl.TEXTURE31);
    const textures = formats.map((format) => {
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      const mips = format === gl.DEPTH_COMPONENT24 ? 1 : levels;
      gl.texStorage2D(gl.TEXTURE_2D, mips, format, width, height);
      const filter = smooth && format !== gl.DEPTH_COMPONENT24 ? gl.LINEAR : gl.NEAREST;
      gl.texParameteri(
        gl.TEXTURE_2D,
        gl.TEXTURE_MIN_FILTER,
        mips > 1 ? gl.LINEAR_MIPMAP_LINEAR : filter,
      );
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      return texture;
    });
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
    const buffers: number[] = [];
    textures.forEach((texture, i) => {
      if (formats[i] === gl.DEPTH_COMPONENT24) {
        gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, texture, 0);
      } else {
        const slot = gl.COLOR_ATTACHMENT0 + buffers.length;
        gl.framebufferTexture2D(gl.FRAMEBUFFER, slot, gl.TEXTURE_2D, texture, 0);
        buffers.push(slot);
      }
    });
    gl.drawBuffers(buffers.length ? buffers : [gl.NONE]);
    return { frame, textures, width, height };
  }

  // Store the three channels in separate layers of one texture.
  // This keeps the light pass within WebGL 2's 16 fragment samplers.
  #lattice(size: number): Target {
    const gl = this.#gl;
    const frame = gl.createFramebuffer();
    const texture = gl.createTexture();
    const width = (size * size * 3) / 2;
    const kind = gl.TEXTURE_2D_ARRAY;
    this.#bind("from", texture, kind);
    gl.texStorage3D(kind, 1, gl.RGBA16F, width, size, 3);
    gl.texParameteri(kind, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(kind, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(kind, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(kind, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
    const channels = [gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1, gl.COLOR_ATTACHMENT2];
    channels.forEach((slot, i) => gl.framebufferTextureLayer(gl.FRAMEBUFFER, slot, texture, 0, i));
    gl.drawBuffers(channels);
    return { frame, textures: [texture], width, height: size };
  }

  #drop(target: Target | undefined): void {
    if (!target) return;
    this.#gl.deleteFramebuffer(target.frame);
    for (const texture of target.textures) this.#gl.deleteTexture(texture);
  }

  #makeShadows(): void {
    const gl = this.#gl;
    const texture = gl.createTexture();
    this.#bind("shadows", texture, gl.TEXTURE_2D_ARRAY);
    this.#bind("shadow_depths", texture, gl.TEXTURE_2D_ARRAY);
    gl.texStorage3D(
      gl.TEXTURE_2D_ARRAY,
      1,
      gl.DEPTH_COMPONENT32F,
      this.#shadowSize,
      this.#shadowSize,
      RINGS.length + 1,
    );
    // One picture, read in two ways: compared, and as it is.
    [gl.COMPARE_REF_TO_TEXTURE, gl.NONE].forEach((mode, i) => {
      const sampler = gl.createSampler();
      const filter = i === 0 ? gl.LINEAR : gl.NEAREST;
      gl.samplerParameteri(sampler, gl.TEXTURE_COMPARE_MODE, mode);
      gl.samplerParameteri(sampler, gl.TEXTURE_COMPARE_FUNC, gl.LEQUAL);
      gl.samplerParameteri(sampler, gl.TEXTURE_MIN_FILTER, filter);
      gl.samplerParameteri(sampler, gl.TEXTURE_MAG_FILTER, filter);
      gl.samplerParameteri(sampler, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.samplerParameteri(sampler, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.bindSampler(unit(i === 0 ? "shadows" : "shadow_depths"), sampler);
    });
    this.#shadowFrames = Array.from({ length: RINGS.length + 1 }, (_, layer) => {
      const frame = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
      gl.framebufferTextureLayer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, texture, 0, layer);
      gl.drawBuffers([gl.NONE]);
      return frame;
    });
  }

  resize(width: number, height: number): void {
    if (width === this.#width && height === this.#height) return;
    const gl = this.#gl;
    for (const old of [
      this.#gbuffer,
      this.#open,
      this.#lit,
      this.#air,
      this.#sharp,
      ...this.#pasts,
      ...this.#bloom,
    ])
      this.#drop(old);
    if (this.#paint) gl.deleteFramebuffer(this.#paint.frame);
    this.#width = width;
    this.#height = height;
    const HDR = gl.RGBA16F;
    this.#gbuffer = this.#target(
      width,
      height,
      [gl.RGBA8, HDR, gl.RG16F, gl.DEPTH_COMPONENT24],
      false,
    );
    // The same tint, normal and roughness targets for tyre prints.
    // Preserve occlusion and material IDs in their alpha channels.
    const frame = gl.createFramebuffer();
    const [tint, face, , depth] = this.#gbuffer.textures;
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
    gl.framebufferTexture2D(
      gl.FRAMEBUFFER,
      gl.COLOR_ATTACHMENT0,
      gl.TEXTURE_2D,
      tint as WebGLTexture,
      0,
    );
    gl.framebufferTexture2D(
      gl.FRAMEBUFFER,
      gl.COLOR_ATTACHMENT1,
      gl.TEXTURE_2D,
      face as WebGLTexture,
      0,
    );
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    gl.framebufferTexture2D(
      gl.FRAMEBUFFER,
      gl.DEPTH_ATTACHMENT,
      gl.TEXTURE_2D,
      depth as WebGLTexture,
      0,
    );
    this.#paint = { frame, textures: [], width, height };
    const half = [Math.ceil(width / 2), Math.ceil(height / 2)] as const;
    this.#open = this.#target(...half, [HDR], false);
    this.#air = this.#target(...half, [HDR]);
    this.#lit = this.#target(width, height, [HDR]);
    this.#sharp = this.#target(width, height, [HDR]);
    this.#pasts = [this.#target(width, height, [HDR]), this.#target(width, height, [HDR])];
    this.#bloom = [];
    for (let w = half[0], h = half[1], n = 0; n < 6 && Math.min(w, h) > 4; n++) {
      this.#bloom.push(this.#target(w, h, [gl.R11F_G11F_B10F]));
      w = Math.ceil(w / 2);
      h = Math.ceil(h / 2);
    }
    this.#before = undefined;
  }

  // --- Taking parcels ---

  // Make distance levels in parallel with the forest. A failed
  // worker leaves the original full-resolution geometry in use.
  simplify(signal: AbortSignal): void {
    let worker: Worker;
    try {
      worker = new Worker(new URL("./drive/detail.worker.ts", import.meta.url), { type: "module" });
    } catch {
      return;
    }
    this.#work = worker;
    const stop = () => {
      this.#work = undefined;
      worker.terminate();
      signal.removeEventListener("abort", stop);
    };
    signal.addEventListener("abort", stop, { once: true });
    worker.addEventListener("error", stop);
    let pending = 8; // Six shells, the seated driver and the helmet.
    worker.addEventListener(
      "message",
      ({ data: { name, error, indices } }: MessageEvent<Reduced>) => {
        const close = this.#meshes.get(name);
        const gl = this.#gl;
        if (close && !signal.aborted && indices.length < close.count) {
          const mesh: Mesh = {
            bounds: close.bounds,
            buffer: close.buffer,
            corners: gl.createBuffer(),
            count: indices.length,
            bonnet: 0,
            arrays: new Map(),
            indexType: indices.BYTES_PER_ELEMENT === 2 ? gl.UNSIGNED_SHORT : gl.UNSIGNED_INT,
          };
          gl.bindVertexArray(null);
          gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, mesh.corners);
          gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, indices, gl.STATIC_DRAW);
          close.distant = { error, mesh };
        }
        if (--pending === 0) stop();
      },
    );
  }

  // Index offsets in the next mesh. Only a shell has a windscreen sill
  // and a dashboard to reflect. The occupant contributes the pedal box.
  sections(body: Uint32Array): void {
    this.#sections.set(body[0]!, {
      start: body[1]!,
      count: body[2]!,
      exterior: body[3]!,
      end: body[4]!,
      sill: new Float32Array(body.buffer, body.byteOffset, body.length)[5]!,
    });
  }

  mesh(body: Uint32Array): void {
    const gl = this.#gl;
    const [name = 0, words = 0] = body;
    const points = body.subarray(2, 2 + words);
    const corners = body.subarray(2 + words);
    const indices = elements(points, corners, this.#sections.get(name));
    const tread = tyreRanges(name, points, corners);
    if (name >= MIRRORS && name < MIRRORS + 6) {
      // The centre fan on the plane mirror gives its mounting point in
      // panel millimetres. Keep the placement data in the Squid mesh.
      const floats = new Float32Array(points.buffer, points.byteOffset, points.length);
      for (let i = 0; i < points.length; i += 8) {
        if (((points[i + 7]! >>> 16) & 255) !== 15) continue;
        if (floats[i + 4] !== 0.5 || floats[i + 5] !== 0.5) continue;
        this.#rearCentres.set(floats.subarray(i + 1, i + 3), (name - MIRRORS) * 2);
        break;
      }
    }
    if (name >= 284 && name < 290) this.#windows.set(name - 284, apertures(points, corners));
    if (name >= SHELL && name < SHELL + 6) {
      // The lighting and shadow passes use the closed shell (290–295).
      this.#lenses.set(290 + name - SHELL, lensBounds(points));
      if (!this.#weak) {
        const panel = gl.createTexture();
        this.#bind("opens", panel);
        gl.texImage2D(
          gl.TEXTURE_2D,
          0,
          gl.R16F,
          WIDTH,
          LENGTH,
          0,
          gl.RED,
          gl.FLOAT,
          catchment(points, corners),
        );
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        this.#panels.set(name, panel);
      }
    }
    const mesh: Mesh = {
      // Rigid panes need no margin for wind or arm movement.
      bounds: bounds(points, name >= 284 && name < 290 ? 0 : undefined),
      buffer: gl.createBuffer(),
      corners: gl.createBuffer(),
      tread,
      cabin: cabinRanges(name, points, indices),
      count: tread?.end ?? corners.length,
      indexType: indices.BYTES_PER_ELEMENT === 2 ? gl.UNSIGNED_SHORT : gl.UNSIGNED_INT,
      bonnet: indices.length - corners.length,
      arrays: new Map(),
    };
    gl.bindVertexArray(null);
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.buffer);
    gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, mesh.corners);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, indices, gl.STATIC_DRAW);
    this.#meshes.set(name, mesh);
    if (this.#work && (mesh.bonnet > 0 || name === OCCUPANT || name === HELMET)) {
      const copy = body.slice();
      this.#work.postMessage(copy, [copy.buffer]);
    }
  }

  /** The corners of a mesh, joined with the places where copies of it stand. */
  #array(mesh: Mesh, herdName: number): WebGLVertexArrayObject {
    const found = mesh.arrays.get(herdName);
    if (found) return found;
    const gl = this.#gl;
    const array = gl.createVertexArray();
    gl.bindVertexArray(array);
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.buffer);
    for (let i = 0; i < 5; i++) gl.enableVertexAttribArray(i);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 32, 0);
    gl.vertexAttribPointer(1, 4, gl.INT_2_10_10_10_REV, true, 32, 12);
    gl.vertexAttribPointer(2, 2, gl.FLOAT, false, 32, 16);
    gl.vertexAttribPointer(3, 4, gl.UNSIGNED_BYTE, true, 32, 24);
    gl.vertexAttribIPointer(4, 4, gl.UNSIGNED_BYTE, 32, 28);
    const herd = this.#herds.get(herdName);
    if (herd) {
      gl.bindBuffer(gl.ARRAY_BUFFER, herd.buffer);
      gl.enableVertexAttribArray(5);
      gl.vertexAttribPointer(5, 4, gl.FLOAT, false, 16, 0);
      gl.vertexAttribDivisor(5, 1);
    }
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, mesh.corners);
    mesh.arrays.set(herdName, array);
    return array;
  }

  herd(body: Uint32Array): void {
    const name = body[0] ?? 0;
    const words = body.subarray(1);
    if (name >= PATCHES) {
      // Static source data must survive the next guest call. Only send
      // the part visible to the current lens to the graphics card.
      this.#coverPatches.set(name, new Float32Array(words.slice().buffer));
      if (this.#plants.length < words.length) this.#plants = new Float32Array(words.length);
    } else this.#instances(name, words, words.length);
  }

  #instances(name: number, words: Uint32Array | Float32Array, used: number): Herd {
    const gl = this.#gl;
    let herd = this.#herds.get(name);
    if (!herd) {
      herd = { buffer: gl.createBuffer(), count: 0, size: 0 };
      this.#herds.set(name, herd);
    }
    herd.count = used / 4;
    gl.bindBuffer(gl.ARRAY_BUFFER, herd.buffer);
    if (used > herd.size) {
      herd.size = used;
      gl.bufferData(gl.ARRAY_BUFFER, words, gl.DYNAMIC_DRAW, 0, used);
    } else if (used) gl.bufferSubData(gl.ARRAY_BUFFER, 0, words, 0, used);
    return herd;
  }

  picture(body: Uint32Array): void {
    const gl = this.#gl;
    const [index = 0, width = 1, height = 1] = body;
    const names: (Unit | undefined)[] = [
      "grain",
      "spatter",
      "clouds",
      undefined,
      undefined,
      "letters",
      "signs",
      "chart",
    ];
    const name = names[index] ?? "grain";
    this.#bind(name, gl.createTexture());
    const words = body.subarray(3);
    const { byteOffset, byteLength } = words;
    if (name === "chart") {
      const heights = new Float32Array(words.buffer, byteOffset, words.length);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG16F, width, height, 0, gl.RG, gl.FLOAT, heights);
    } else {
      const bytes = new Uint8Array(words.buffer, byteOffset, byteLength);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
      gl.generateMipmap(gl.TEXTURE_2D);
      const fine = gl.getExtension("EXT_texture_filter_anisotropic");
      if (fine && !this.#weak) {
        const most = Number(gl.getParameter(fine.MAX_TEXTURE_MAX_ANISOTROPY_EXT));
        gl.texParameterf(gl.TEXTURE_2D, fine.TEXTURE_MAX_ANISOTROPY_EXT, Math.min(8, most));
      }
    }
    const mips = name !== "chart";
    gl.texParameteri(
      gl.TEXTURE_2D,
      gl.TEXTURE_MIN_FILTER,
      mips ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR,
    );
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    const wrap = name === "chart" ? gl.CLAMP_TO_EDGE : gl.REPEAT;
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, wrap);
  }

  loose(
    name:
      | "aerosol"
      | "jets"
      | "sheets"
      | "pressure"
      | "rear-drops"
      | "rear-ridges"
      | "rear-film"
      | "rear-streams"
      | "rear-impacts"
      | "drops"
      | "film"
      | "impacts"
      | "streams"
      | "ridges"
      | "puffs"
      | "gravel"
      | "fallen"
      | "skids"
      | "flat"
      | "instruments",
    words: Uint32Array,
  ): void {
    const gl = this.#gl;
    const kept = this.#loose.get(name);
    if (!kept) return;
    kept.count = words.length / (4 * piecesOf(name));
    gl.bindBuffer(gl.ARRAY_BUFFER, kept.buffer);
    gl.bufferData(gl.ARRAY_BUFFER, words, gl.STREAM_DRAW);
  }

  pressure(words: Uint32Array): void {
    this.#waterStep = new Float32Array(words.buffer, words.byteOffset, 1)[0] ?? 0;
    this.loose("pressure", words.subarray(1));
  }

  // The field lives in world XZ. Shift its origin in whole cells so a
  // moving camera cannot tow waves along or blur the surface each frame.
  #pools(eye: V3, time: number): void {
    const gl = this.#gl;
    const target = this.#pressure;
    const n = target.width;
    const cell = 32 / n;
    const x = Math.round(eye[0] / cell);
    const z = Math.round(eye[2] / cell);
    const elapsed = this.#waterStep;
    this.#waterStep = 0;
    const reset = Math.abs(time - this.#waterTime - elapsed) > 0.01;
    this.#waterTime = time;
    const pushed = elapsed > 0 && (this.#loose.get("pressure")?.count ?? 0) > 0;
    const wasWet = this.#wetFor > 0;
    this.#wetFor = pushed ? 3.5 : reset ? 0 : Math.max(0, this.#wetFor - elapsed);
    let [old, next] = this.#waves;
    this.#bind("ripples", old.textures[0] as WebGLTexture);
    if (!wasWet && !pushed) return;
    if (!this.#wetFor) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, old.frame);
      gl.clearColor(0, 0, 0, 0);
      gl.clear(gl.COLOR_BUFFER_BIT);
      return;
    }

    let dx = reset ? n : x - this.#waterX;
    let dz = reset ? n : z - this.#waterZ;
    this.#waterX = x;
    this.#waterZ = z;
    if (elapsed === 0 && dx === 0 && dz === 0) return;
    const steps = Math.max(1, Math.ceil(elapsed * 20 - 0.00001));
    const dt = elapsed / steps;
    const stamp = this.#program("pressure", pressureVertex, pressureFragment);
    gl.disable(gl.DEPTH_TEST);
    gl.viewport(0, 0, n, n);
    for (let i = 0; i < steps; i++) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame);
      gl.clearColor(0, 0, 0, 0);
      gl.clear(gl.COLOR_BUFFER_BIT);
      if (pushed) {
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.ONE, gl.ONE);
        gl.useProgram(stamp.program);
        gl.uniform2f(stamp.at("centre"), x * cell, z * cell);
        gl.uniform2f(stamp.at("interval"), i * dt, (i + 1) * dt);
        this.#drawLoose("pressure", stamp, gl.TRIANGLE_STRIP, true);
        gl.disable(gl.BLEND);
      }

      // Reuse the colour pass's unit before its inputs are bound.
      this.#bind("fresh", target.textures[0] as WebGLTexture);
      const { at } = this.#pass(next, "ripples", ripples);
      gl.uniform1i(at("pressure"), unit("fresh"));
      gl.uniform2i(at("offset"), dx, dz);
      gl.uniform1f(at("dt"), dt);
      this.#cover();
      this.#bind("ripples", next.textures[0] as WebGLTexture);
      [old, next] = [next, old];
      dx = dz = 0;
    }
    this.#waves[0] = old;
    this.#waves[1] = next;
    gl.enable(gl.DEPTH_TEST);
  }

  rearRain(words: Uint32Array): void {
    this.#wetRear = this.#backlight !== null;
    this.loose("rear-drops", words.subarray(3));
  }

  rain(words: Uint32Array): void {
    this.#wetFront = true;
    this.#glass.set(new Float32Array(words.buffer, words.byteOffset, 3));
    this.loose("drops", words.subarray(3));
  }

  workLights(words: Uint32Array): void {
    this.#blockData.set(new Float32Array(words.buffer, words.byteOffset, words.length), 368);
  }

  lights(words: Uint32Array): void {
    const lamps = new Float32Array(words.buffer, words.byteOffset, words.length);
    this.#blockData.set(lamps.subarray(0, 96), 172);
    this.#reverse.set(lamps.subarray(96, 120));
  }

  dashboard(cues: Float32Array): void {
    this.#limiter = cues[11] ?? 7600;
    this.#seat = cues[12] ?? 1;
    this.#chassis = cues[10] ?? 0;
    const cover = cues[29] ?? 0;
    this.#blockData[284] = cues[27] ?? 1;
    this.#blockData[285] = cover;
    this.#blockData[286] = 1.09 - 0.36 * cover * cover;
    this.#blockData[287] = 0.9 + 0.46 * cover * cover;
  }

  marks(words: Uint32Array): void {
    this.#marks.set(new Float32Array(words.buffer, words.byteOffset, words.length));
    let offset = 6;
    for (let car = 0; car < 6; car++) {
      this.#markStart[car] = offset;
      offset += 12 * this.#marks[car]!;
    }
  }

  condition(values: Float32Array): void {
    this.#condition.set(values);
    this.#blockData.set(values.subarray(RETRACTORS, RETRACTORS + 8), LIFT);
    for (let car = 0; car < this.#models.length / POSE_STRIDE; car++) {
      const normal = roadNormal(this.#models, car, this.#condition);
      this.#roadUp.set(normal, car * 6);
      tyreFootprints(this.#footprints, this.#models, car, this.#condition, normal);
      this.#roadUp.set(roadNormal(this.#models, car, this.#condition, 1), car * 6 + 3);
    }
  }

  models(words: Uint32Array): void {
    this.#wetFront = false;
    this.#wetRear = false;
    this.#models = new Float32Array(words.slice().buffer);
    this.#best[0] = 0;
  }

  posts(words: Uint32Array): void {
    this.#posts = new Float32Array(words.slice().buffer);
  }

  draws(words: Uint32Array): void {
    const numbers = new Float32Array(words.buffer, words.byteOffset, words.length);
    this.#draws = [];
    const fleet = this.#blockData.subarray(172, 268);
    this.#mounts.fill(0);
    this.#lampPairs.fill(0);
    this.#clearLens.fill(0);
    this.#stopLens.fill(0);
    for (let i = 0; i + 7 < words.length; i += 8) {
      const lens = this.#lenses.get(words[i + 1]!);
      if (lens) {
        const car = words[i + 3]! / FRAMES_PER_CAR;
        this.#lampPairs.set(lens.pair, 4 * car);
        this.#lightSize.set(lens.radii, 4 * car);
        placeLamps(
          this.#mounts,
          car,
          lens,
          fleet,
          this.#condition,
          this.#reverse,
          this.#clearLens,
          this.#stopLens,
        );
      }
      this.#draws.push({
        program: words[i] ?? 0,
        mesh: words[i + 1] ?? 0,
        herd: words[i + 2] ?? NONE,
        model: words[i + 3] ?? NONE,
        passes: words[i + 4] ?? 0,
        coat: words[i + 5] ?? 0,
        badge: words[i + 6] ?? 0,
        brake: numbers[i + 7] ?? 0,
      });
    }
  }

  // --- Before the first frame ---

  async materials(signal: AbortSignal, progress?: (n: number) => void): Promise<void> {
    let count = 0;
    const gl = this.#gl;
    const texture = gl.createTexture();
    const target = gl.TEXTURE_2D_ARRAY;
    const side = this.#weak ? 512 : 1024;
    this.#bind("materials", texture, target);
    gl.texStorage3D(target, Math.log2(side) + 1, gl.RGBA8, side, side, MATERIALS.length + 4);
    const skyMap = new URL("./drive/materials/overcast.webp", import.meta.url).href;
    const sheets = [...MATERIALS, skyMap];
    await Promise.all(
      sheets.map(async (url, layer) => {
        const panorama = layer === MATERIALS.length;
        const response = await fetch(url, { signal });
        if (!response.ok) throw new Error(`Missing material ${url}`);
        const map = await createImageBitmap(await response.blob(), {
          colorSpaceConversion: "none",
          premultiplyAlpha: "none",
          resizeWidth: panorama ? 2 * side : side,
          resizeHeight: panorama ? side / 2 : side,
          resizeQuality: "high",
        });
        try {
          if (signal.aborted) return;
          if (panorama) {
            // Bake the upper hemisphere into the sky cube once, then
            // discard the original. Wrap at the meridian, never at the pole.
            this.#panorama = gl.createTexture();
            this.#bind("panorama", this.#panorama);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, map);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
          } else {
            this.#bind("materials", texture, target);
            gl.texSubImage3D(target, 0, 0, 0, layer, side, side, 1, gl.RGBA, gl.UNSIGNED_BYTE, map);
          }
        } finally {
          map.close();
          if (!signal.aborted) progress?.((++count / sheets.length) * 0.2);
        }
      }),
    );
    if (signal.aborted) return;
    this.#bind("materials", texture, target);
    gl.generateMipmap(target);
    const fine = gl.getExtension("EXT_texture_filter_anisotropic");
    if (fine && !this.#weak) {
      gl.texParameterf(
        target,
        fine.TEXTURE_MAX_ANISOTROPY_EXT,
        Math.min(8, Number(gl.getParameter(fine.MAX_TEXTURE_MAX_ANISOTROPY_EXT))),
      );
    }
  }

  /** The sky takes a while, so it is painted a strip at a time. True when it is done. */
  prepare(sun: V3, progress?: (n: number) => void): boolean {
    const gl = this.#gl;
    if (!this.#skySteps.length) {
      const size = this.#heavenSize;
      const frame = gl.createFramebuffer();
      const rows = size;
      for (let side = 0; side < 6; side++) {
        for (let y = 0; y < size; y += rows) {
          this.#skySteps.push(() => {
            this.#sendFrame({ sun });
            gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
            gl.framebufferTexture2D(
              gl.FRAMEBUFFER,
              gl.COLOR_ATTACHMENT0,
              gl.TEXTURE_CUBE_MAP_POSITIVE_X + side,
              this.#heaven,
              0,
            );
            const { program, at } = this.#program("sky", screen, sky);
            gl.useProgram(program);
            gl.uniformMatrix3fv(at("face_turn"), false, (SIDES[side] ?? []).flat());
            gl.enable(gl.SCISSOR_TEST);
            gl.scissor(0, y, size, rows);
            gl.viewport(0, 0, size, size);
            this.#cover();
            gl.disable(gl.SCISSOR_TEST);
          });
        }
      }
      this.#skySteps.push(
        () => {
          this.#bind("heaven", this.#heaven, gl.TEXTURE_CUBE_MAP);
          gl.generateMipmap(gl.TEXTURE_CUBE_MAP);
          this.#measureSky(frame);
          gl.deleteTexture(this.#panorama);
          this.#panorama = null;
          gl.deleteFramebuffer(frame);
        },
        () => this.#takeBranch(),
        () => this.#takeTree(),
        // Building programs is slow the first time. Do it before anybody watches.
        () => KINDS.forEach((_, kind) => this.#surface(kind, "")),
        () => [0, 1, 2, AXLES].forEach((kind) => this.#surface(kind, "OUTSIDE SHADOW")),
        () => [0, 2, 3, 4, AXLES].forEach((kind) => this.#surface(kind, "OUTSIDE MIRROR")),
        () => this.#program("sheets", sheetVertex, sheetFragment),
        () => this.#program("jets", jetVertex, jetFragment),
        () => this.#program("aerosol", aerosolVertex, aerosolFragment),
        () => this.#program("gravel", gravelVertex, gravelFragment),
        () => this.#program("fallen", fallenVertex, fallenFragment),
        () => this.#program("fall", fall, fallFragment),
        () => !this.#weak && this.#program("rebound", rebound, fallFragment, "REBOUND"),
        () => this.#program("beams", beamVertex, beamFragment),
        () => this.#program("scuttle", scuttleVertex, scuttleFragment),
        () => this.#program("light", lightVertex, light),
      );
      this.#skySteps.reverse();
      this.#skyTotal = this.#skySteps.length;
    }
    const steps = 2;
    for (let i = 0; i < steps; i++) this.#skySteps.pop()?.();
    progress?.(0.94 - 0.27 * (this.#skySteps.length / this.#skyTotal));
    return !this.#skySteps.length;
  }

  /** Sums the sky up in nine colours: how much light falls on a face turned any way. */
  #measureSky(frame: WebGLFramebuffer): void {
    const gl = this.#gl;
    const size = 16;
    const level = Math.log2(this.#heavenSize / size);
    const sums = new Float64Array(27);
    let all = 0;
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
    SIDES.forEach(([right, top, middle], side) => {
      gl.framebufferTexture2D(
        gl.FRAMEBUFFER,
        gl.COLOR_ATTACHMENT0,
        gl.TEXTURE_CUBE_MAP_POSITIVE_X + side,
        this.#heaven,
        level,
      );
      const data = new Float32Array(size * size * 4);
      gl.readPixels(0, 0, size, size, gl.RGBA, gl.FLOAT, data);
      for (let y = 0; y < size; y++)
        for (let x = 0; x < size; x++) {
          const s = ((x + 0.5) / size) * 2 - 1;
          const t = ((y + 0.5) / size) * 2 - 1;
          const long = Math.hypot(s, t, 1);
          const share = 1 / long ** 3;
          all += share;
          const [dx, dy, dz] = [0, 1, 2].map(
            (k) => ((right[k] ?? 0) * s + (top[k] ?? 0) * t + (middle[k] ?? 0)) / long,
          ) as V3;
          const shapes = [
            0.282095,
            0.488603 * dy,
            0.488603 * dz,
            0.488603 * dx,
            1.092548 * dx * dy,
            1.092548 * dy * dz,
            0.315392 * (3 * dz * dz - 1),
            1.092548 * dx * dz,
            0.546274 * (dx * dx - dy * dy),
          ];
          shapes.forEach((shape, n) => {
            for (let c = 0; c < 3; c++)
              sums[n * 3 + c] =
                (sums[n * 3 + c] ?? 0) + shape * share * (data[(y * size + x) * 4 + c] ?? 0);
          });
        }
    });
    const folded = [
      0.282095, 0.488603, 0.488603, 0.488603, 1.092548, 1.092548, 0.315392, 1.092548, 0.546274,
    ];
    folded.forEach((shape, n) => {
      const soften = n === 0 ? 1 : n < 4 ? 2 / 3 : 1 / 4;
      for (let c = 0; c < 3; c++)
        this.#glow[n * 4 + c] = (sums[n * 3 + c] ?? 0) * ((4 * Math.PI) / all) * shape * soften;
    });
  }

  // Each spray has two sheets. Coverage weights both the colour and
  // the local slopes and transmission when combining leaves and mips.
  #takeBranch(): void {
    const gl = this.#gl;
    const sprays = [296, 297];
    const side = this.#weak ? 512 : 1024;
    const target = this.#target(side, side, [gl.RGBA8, gl.RGBA8]);
    gl.viewport(0, 0, side, side);
    gl.clearColor(0, 0, 0, 0);
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    const branch = this.#program("branch", twigVertex, twigFragment);
    gl.useProgram(branch.program);
    gl.activeTexture(gl.TEXTURE0 + unit("materials"));
    for (const [layer, name] of sprays.entries()) {
      const mesh = this.#meshes.get(name);
      if (!mesh) throw new Error("Missing branch mesh " + name);
      gl.clear(gl.COLOR_BUFFER_BIT);
      gl.bindVertexArray(this.#array(mesh, NONE));
      gl.drawElements(gl.TRIANGLES, mesh.count, mesh.indexType, 0);
      for (let sheet = 0; sheet < 2; sheet++) {
        gl.readBuffer(gl.COLOR_ATTACHMENT0 + sheet);
        gl.copyTexSubImage3D(
          gl.TEXTURE_2D_ARRAY,
          0,
          0,
          0,
          MATERIALS.length + layer + sheet * sprays.length,
          0,
          0,
          side,
          side,
        );
      }
    }
    gl.disable(gl.BLEND);
    gl.generateMipmap(gl.TEXTURE_2D_ARRAY);
    this.#drop(target);
  }

  /** The distant trees use the same material and profile as the close ones. */
  #takeTree(): void {
    const gl = this.#gl;
    const fir = this.#meshes.get(260);
    const cherry = this.#meshes.get(271);
    if (!fir || !cherry) return;
    const one: Herd = { buffer: gl.createBuffer(), count: 1, size: 4 };
    this.#herds.set(TREE_CAPTURE, one);
    gl.bindBuffer(gl.ARRAY_BUFFER, one.buffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 0, 16]), gl.STATIC_DRAW);
    const height = this.#weak ? 320 : 640;
    const width = 2 * height;
    const target = this.#target(width, height * 3, [
      gl.RGBA8,
      gl.RGBA8,
      gl.RG16F,
      gl.DEPTH_COMPONENT24,
    ]);
    const { program, at } = this.#program("capture", solid, surface, "STAND LEAF OUTSIDE CAPTURE");
    gl.useProgram(program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.enable(gl.DEPTH_TEST);
    this.#sendFrame({ eye: [0, 0, 0] });
    // Each row has two firs and one wild cherry. The six fir crowns
    // use exactly the growth parameters of their roadside counterparts.
    // The full resolution texture is 1280 × 1920.
    for (let row = 0; row < 3; row++) {
      for (const [mesh, x, pixels, span, form] of [
        [fir, 0, height / 2, 0.6, 2 * row],
        [fir, height / 2, height / 2, 0.6, 2 * row + 1],
        [cherry, height, height, 1.02, 6 + row],
      ] as const) {
        gl.uniform1f(at("captureAngle"), 0.39 + 2.4 * form);
        gl.uniform1f(at("captureForm"), form);
        gl.viewport(x, row * height, pixels, height);
        const flat = [2 / span, 0, 0, 0, 0, 2 / 1.12, 0, 0, 0, 0, -1, 0, 0, -1.01 / 1.12, 0, 1];
        gl.uniformMatrix4fv(at("view"), false, flat);
        gl.bindVertexArray(this.#array(mesh, TREE_CAPTURE));
        gl.drawElementsInstanced(gl.TRIANGLES, mesh.count, mesh.indexType, 0, 1);
      }
    }
    gl.disable(gl.DEPTH_TEST);
    (["tree_tint", "tree_face"] as const).forEach((name, i) => {
      // Storage with a single level cannot hold smaller copies, so move it.
      const texture = gl.createTexture();
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, target.frame);
      gl.readBuffer(gl.COLOR_ATTACHMENT0 + i);
      this.#bind(name, texture);
      gl.copyTexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 0, 0, width, height * 3, 0);
      gl.generateMipmap(gl.TEXTURE_2D);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    });
    this.#drop(target);
  }

  // --- A frame ---

  #sendFrame(set: {
    lens?: Matrix;
    unlens?: Matrix;
    still?: Matrix;
    before?: Matrix;
    suns?: Matrix[];
    eye?: V3;
    time?: number;
    sun?: V3;
    dt?: number;
    mood?: number[];
    lights?: number;
  }): void {
    const data = this.#blockData;
    if (set.lens) data.set(set.lens, 0);
    if (set.unlens) data.set(set.unlens, 16);
    if (set.still) data.set(set.still, 32);
    if (set.before) data.set(set.before, 48);
    set.suns?.forEach((matrix, i) => data.set(matrix, 64 + i * 16));
    if (set.eye) data.set(set.eye, 112);
    if (set.time !== undefined) data[115] = set.time % 1000;
    if (set.sun) data.set(set.sun, 116);
    data[119] = this.#frame % 4096;
    const [w, h] = [this.#width || 1, this.#height || 1];
    data.set([w, h, 1 / w, 1 / h], 120);
    data.set(RINGS, 124);
    if (set.dt !== undefined) data[127] = set.dt;
    if (set.mood) data.set(set.mood, 128);
    data.set(this.#mirrorAt, 132);
    if (set.lights !== undefined) data[135] = set.lights;
    data.set(this.#glow, 136);
    const gl = this.#gl;
    gl.bindBuffer(gl.UNIFORM_BUFFER, this.#block);
    gl.bufferSubData(gl.UNIFORM_BUFFER, 0, data);
  }

  #cover(): void {
    this.#gl.bindVertexArray(this.#empty);
    this.#gl.drawArrays(this.#gl.TRIANGLES, 0, 3);
  }

  #pass(target: Target | null, name: string, fragment: string, vertex = screen): Program {
    const gl = this.#gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target?.frame ?? null);
    gl.viewport(
      0,
      0,
      target?.width ?? gl.drawingBufferWidth,
      target?.height ?? gl.drawingBufferHeight,
    );
    const made = this.#program(name, vertex, fragment);
    gl.useProgram(made.program);
    return made;
  }

  #surface(kind: number, pass: string): Program {
    const features = KINDS[kind] ?? "";
    const vehicle = features.includes("CAR");
    return this.#program(
      `surface ${kind} ${pass}`,
      vehicle ? carVertex : solid,
      kind === 4 && !pass ? crewSurface : vehicle ? carSurface : trackSurface,
      `${features} ${pass}`,
    );
  }

  #model = new Float32Array(16);
  #sendModel(
    place: WebGLUniformLocation | null,
    index: number,
    late: boolean,
    poses = this.#models,
  ): void {
    if (!place) return;
    const m = this.#model;
    m.fill(0);
    m[15] = 1;
    if (index === NONE) m[0] = m[5] = m[10] = 1;
    else {
      const from = index * 24 + (late ? 12 : 0);
      for (let c = 0; c < 4; c++)
        for (let r = 0; r < 3; r++) m[c * 4 + r] = poses[from + c * 3 + r] ?? 0;
    }
    this.#gl.uniformMatrix4fv(place, false, m);
  }

  #drawAll(
    bit: number,
    pass: string,
    view: Matrix | undefined,
    viewer: V3,
    lamp = -1,
    insideGlass = false,
    mirrorGlass = false,
  ): void {
    const gl = this.#gl;
    let hasMirrorGlass = false;
    const pane = bit === GLAZING || bit === DOORS;
    const exitPane = pass === "EXIT";
    const clip = this.#frustum;
    clip.set(view ?? this.#blockData, this.#blockData);
    let last: Program | undefined;
    for (const draw of this.#draws) {
      if (!(draw.passes & bit)) continue;
      if (exitPane && !this.#exits[draw.model / FRAMES_PER_CAR]) continue;
      if (insideGlass) gl.cullFace(draw.model === 0 ? gl.FRONT : gl.BACK);
      if (lamp >= 0) {
        if (draw.model === lamp * FRAMES_PER_CAR) continue;
        // On slower devices only the player's beams need the bank,
        // crowd and rails. A rival is still blocked by every other car.
        if (lamp > 0 && this.#weak && draw.model === NONE) continue;
      }
      let mesh = this.#meshes.get(draw.mesh);
      if (mirrorGlass && !mesh?.cabin) continue;
      let herd = draw.herd === NONE ? undefined : this.#herds.get(draw.herd);
      if (draw.program === 3) {
        const patch = this.#coverPatches.get(draw.herd);
        if (!patch) continue;
        const used = clip.cover(
          draw.mesh - TUFT,
          patch,
          this.#plants,
          this.#weak,
          bit === MIRRORED,
        );
        if (!used) continue;
        herd = this.#instances(draw.herd, this.#plants, used);
      }
      if (!mesh || (draw.herd !== NONE && !herd?.count)) continue;
      // Clipping posts have articulated world transforms, but no
      // vehicle slot, tyre contacts, paint or driver uniforms.
      const post = draw.mesh === BOLLARDS || draw.mesh === BOLLARDS + 1;
      if (post) {
        const pose = draw.badge * 24 + 9;
        const m = this.#posts;
        if (
          pose + 2 >= m.length ||
          clip.outside(m[pose]!, m[pose + 1]!, m[pose + 2]!, 0.82, 0.82, 0.82)
        )
          continue;
      } else if (bit === REFLECTED) {
        const i = draw.model / FRAMES_PER_CAR;
        const matrix = this.#roadViews.subarray(16 * i, 16 * i + 16);
        if (
          !reflectedView(
            matrix,
            this.#models,
            i,
            viewer,
            this.#blockData[199 + 4 * i]!,
            this.#condition,
            this.#roadOffsets.subarray(3 * i, 3 * i + 3),
          )
        )
          continue;
      } else if (draw.model !== NONE) {
        // Test a rotating car as a whole, including wheels and occupants.
        const pose = Math.floor(draw.model / FRAMES_PER_CAR) * POSE_STRIDE + 9;
        const m = this.#models;
        if (clip.outside(m[pose]!, m[pose + 1]!, m[pose + 2]!, 2.9, 2.1, 2.9)) continue;
        if (bit === SEEN && draw.model !== 0 && mesh.distant && this.#before) {
          // Project the geometric error onto the closest end of the
          // shell, in render pixels. A long lens keeps the detail.
          const lens = this.#before.lens;
          const depth =
            (m[pose]! - viewer[0]) * lens[3]! +
            (m[pose + 1]! - viewer[1]) * lens[7]! +
            (m[pose + 2]! - viewer[2]) * lens[11]!;
          const near = depth - 2.7;
          const car = draw.model / FRAMES_PER_CAR;
          const slot = car * 3 + (draw.mesh === OCCUPANT ? 1 : draw.mesh === HELMET ? 2 : 0);
          const tolerance = this.#reduced[slot] ? 0.83 : 0.68;
          const useSmall = mesh.distant.error * this.#focal < near * tolerance;
          this.#reduced[slot] = Number(useSmall);
          if (useSmall) mesh = mesh.distant.mesh;
        }
      } else if (!herd) {
        const { x, y, z, dx, dy, dz } = mesh.bounds;
        if (clip.outside(x, y, z, dx, dy, dz)) continue;
      }
      const moving = draw.model !== NONE && (bit === SEEN || bit === MIRRORED || bit === REFLECTED);
      const kind = moving && draw.program !== AXLES ? (draw.brake > 1.5 ? 5 : 4) : draw.program;
      const door = bit === DOORS && !this.#weak;
      const program = door
        ? this.#program("driver window", solid, doorFragment)
        : pane
          ? this.#program("windows", solid, windowFragment)
          : this.#surface(kind, pass);
      if (program !== last) {
        gl.useProgram(program.program);
        if (view) gl.uniformMatrix4fv(program.at("view"), false, view);
        if (bit === MIRRORED && moving) gl.uniform3f(program.at("eye_offset"), 0, 0, 0);
        if (pane && !door) gl.uniform1i(program.at("exit_pane"), Number(exitPane));
        if (door) gl.uniform1f(program.at("pupil"), pass === "LIVE" ? 0.00165 : 0);
        if (bit === SEEN && kind === 0)
          gl.uniform2f(program.at("wake_cells"), this.#waterX, this.#waterZ);
        gl.uniform3fv(program.at("viewer"), viewer);
        last = program;
      }
      if (bit === REFLECTED) {
        const i = draw.model / FRAMES_PER_CAR;
        const w = this.#reflections.width / 3;
        const h = this.#reflections.height / 2;
        gl.viewport(w * (i % 3), h * Math.floor(i / 3), w, h);
        gl.uniformMatrix4fv(program.at("view"), false, this.#roadViews, i * 16, 16);
        gl.uniform3fv(program.at("eye_offset"), this.#roadOffsets, i * 3, 3);
      }
      if (kind === AXLES) {
        // These four poses follow the body in the packet. One draw,
        // with a separate spin, camber and loaded tread per instance.
        const car = draw.model / FRAMES_PER_CAR;
        gl.uniform3fv(program.at("axlePose[0]"), this.#models, car * POSE_STRIDE + 24, 4 * 24);
        gl.uniform4fv(
          program.at("axleLoad[0]"),
          this.#condition,
          TREADS + car * 4 * TYRE_FLOATS,
          4 * TYRE_FLOATS,
        );
        gl.uniform3fv(program.at("pavement[0]"), this.#roadUp, car * 6, 6);
        gl.bindVertexArray(this.#array(mesh, draw.herd));
        gl.drawElementsInstanced(gl.TRIANGLES, mesh.count, mesh.indexType, 0, 4);
        continue;
      }
      const transform = post ? draw.badge : draw.model;
      const poses = post ? this.#posts : this.#models;
      this.#sendModel(program.at("model"), transform, false, poses);
      this.#sendModel(program.at("model_before"), transform, true, poses);
      let bent = false;
      if (draw.model !== NONE) {
        const car = Math.floor(draw.model / FRAMES_PER_CAR);
        gl.uniform4fv(program.at("condition"), this.#condition, 4 * car, 4);
        gl.uniform1i(program.at("wheelCentre"), Number(draw.mesh >= HUB && draw.mesh < HUB + 6));
        const panel = draw.mesh === PANEL || (draw.mesh >= CLUSTER && draw.mesh < HUB);
        gl.uniform1i(program.at("inPanel"), Number(panel));
        if (panel) gl.uniform2f(program.at("tach"), this.#rpm, this.#limiter);
        const part = draw.model % FRAMES_PER_CAR;
        if (part > 0 && part <= 4) {
          const index = TREADS + (car * 4 + part - 1) * TYRE_FLOATS;
          gl.uniform4fv(program.at("casing"), this.#condition, index, 4);
          gl.uniform4fv(program.at("flex"), this.#condition, index + 4, 4);
          gl.uniform3fv(program.at("pavement[0]"), this.#roadUp, car * 6, 6);
        }
        if (part === 0) {
          // Both versions of the shell share the same damage field.
          // Wheels, glazing, interior displays and occupants are independent.
          const shell =
            (draw.mesh >= SHELL && draw.mesh < SHELL + 6) || (draw.mesh >= 290 && draw.mesh < 296);
          if (shell && moving)
            gl.uniform1f(program.at("reverse_flux"), this.#reverse[car * 4 + 3]!);
          if (bit === SEEN) {
            const count = shell ? this.#marks[car]! : 0;
            gl.uniform1i(program.at("mark_count"), count);
            if (count)
              gl.uniform4fv(program.at("marks[0]"), this.#marks, this.#markStart[car]!, 12 * count);
          }
          const past = PANEL_WORDS * car;
          const start = FOLDS + past;
          if (shell && this.#condition[start]) {
            bent = true;
            gl.uniform4fv(program.at("folds[0]"), this.#condition, start, PANEL_WORDS);
            let fresh = false;
            if (bit === SEEN) {
              for (let i = 0; i < PANEL_WORDS; i++) {
                if (this.#lastPanels[past + i] !== this.#condition[start + i]) {
                  fresh = true;
                  break;
                }
              }
              if (fresh)
                gl.uniform4fv(program.at("lastFolds[0]"), this.#lastPanels, past, PANEL_WORDS);
            }
            gl.uniform1i(program.at("folded"), fresh ? 2 : 1);
          }
          if (bit === SEEN && kind === 4) {
            gl.uniform1i(
              program.at("driver"),
              car === 0 && this.#crew > 0 && (draw.mesh === OCCUPANT || draw.mesh === HELMET)
                ? this.#focusSample
                  ? 3
                  : this.#liveDials
                    ? 2
                    : 1
                : 0,
            );
            gl.uniform4fv(
              program.at("previousPose[0]"),
              this.#lastDrivers,
              DRIVER_WORDS * car,
              DRIVER_WORDS,
            );
          }
          gl.uniform4fv(program.at("grips"), this.#condition, GRIPS + 4 * car, 4);
          gl.uniform4fv(program.at("gaze"), this.#condition, GAZE + 4 * car, 4);
          if (draw.mesh === OCCUPANT || draw.mesh === HELMET || mesh.cabin)
            gl.uniform1f(program.at("breath"), this.#breaths[car]!);
          if (draw.mesh === HELMET)
            gl.uniform4fv(program.at("sight"), this.#condition, SIGHT + 4 * car, 4);
          gl.uniform4fv(program.at("pedals"), this.#condition, PEDALS + 4 * car, 4);
          gl.uniform2fv(program.at("shoes"), this.#condition, SHOES + 2 * car, 2);
          gl.uniform4fv(program.at("flaps"), this.#condition, FLAPS + 4 * car, 4);
          gl.uniform4fv(program.at("gears"), this.#condition, 24 + 4 * car, 4);
          gl.uniform4fv(program.at("sweep"), this.#condition, 48 + 4 * car, 4);
          gl.uniform4fv(program.at("windscreen"), this.#condition, 72 + 4 * car, 4);
          gl.uniform4fv(program.at("hatch"), this.#condition, 96 + 4 * car, 4);
          gl.uniform4fv(program.at("rear_sweep"), this.#condition, REAR_WIPERS + 4 * car, 4);
          const linkage = FRONT_WIPERS + LINKAGE_WORDS * car;
          gl.uniform4fv(program.at("spindles"), this.#condition, linkage, 4);
          gl.uniform4fv(program.at("wiperArms"), this.#condition, linkage + 6, 4);
          if (pane) {
            gl.uniform2fv(program.at("wiperSweep"), this.#condition, linkage + 4, 2);
            gl.uniform4fv(program.at("blades"), this.#condition, BLADES + 4 * car, 4);
            gl.uniform1f(program.at("airflow"), this.#condition[AIRFLOW + car]!);
            gl.uniform1i(program.at("wet_front"), Number(car === 0 && this.#wetFront));
            gl.uniform1i(program.at("wet_rear"), Number(car === 0 && this.#wetRear));
            gl.uniform1i(program.at("backlight"), unit("fresh"));
          }
          gl.uniform4fv(program.at("scuffs[0]"), this.#condition, 120 + 24 * car, 24);
        }
      }
      const { coat, badge } = draw;
      gl.uniform4f(
        program.at("coat"),
        channel(coat, 16),
        channel(coat, 8),
        channel(coat, 0),
        draw.brake,
      );
      gl.uniform4f(
        program.at("badge"),
        channel(badge, 16),
        channel(badge, 8),
        channel(badge, 0),
        badge >>> 24,
      );
      gl.bindVertexArray(this.#array(mesh, draw.herd));
      if (herd) {
        gl.drawElementsInstanced(gl.TRIANGLES, mesh.count, mesh.indexType, 0, herd.count);
      } else if (mesh.tread && bit === SEEN) {
        // Keep 3D grooves while their depth is resolvable. Measure
        // per wheel so a long lens can isolate the closest tread.
        const j = draw.model * 24 + 9;
        const x = this.#models[j]! - viewer[0];
        const y = this.#models[j + 1]! - viewer[1];
        const z = this.#models[j + 2]! - viewer[2];
        const slot =
          4 * Math.floor(draw.model / FRAMES_PER_CAR) + (draw.model % FRAMES_PER_CAR) - 1;
        const limit = (this.#weak ? 2.8 : 1.65) * (this.#tread[slot] ? 0.79 : 1);
        const range = 0.28 + (0.0072 * this.#focal) / limit;
        const close = x * x + y * y + z * z < range * range;
        this.#tread[slot] = Number(close);
        const offset = close
          ? mesh.tread.start * (mesh.indexType === gl.UNSIGNED_SHORT ? 2 : 4)
          : 0;
        gl.drawElements(
          gl.TRIANGLES,
          close ? mesh.tread.count : mesh.count,
          mesh.indexType,
          offset,
        );
      } else if (mesh.cabin) {
        const { glass, exterior } = mesh.cabin;
        if (pane || mirrorGlass) {
          gl.drawElements(gl.TRIANGLES, glass, mesh.indexType, 0);
        } else if (moving) {
          const bytes = mesh.indexType === gl.UNSIGNED_SHORT ? 2 : 4;
          gl.drawElements(gl.TRIANGLES, mesh.count - glass, mesh.indexType, glass * bytes);
          if (bit === MIRRORED || bit === REFLECTED) hasMirrorGlass = true;
        } else {
          // A closed shell casts shadows without the hidden occupants.
          gl.drawElements(gl.TRIANGLES, exterior, mesh.indexType, 0);
        }
      } else if (bit === DOORS) {
        // The cockpit pass already includes a wet windscreen.
        // Skip the formed front and rear sheets, drawing just the sides.
        const side = this.#windows.get(draw.mesh - 284)!.sideFirst;
        const bytes = mesh.indexType === gl.UNSIGNED_SHORT ? 2 : 4;
        gl.drawElements(gl.TRIANGLES, mesh.count - side, mesh.indexType, side * bytes);
      } else if (kind === 5 && mesh.bonnet > 0) {
        const offset = mesh.count * (mesh.indexType === gl.UNSIGNED_SHORT ? 2 : 4);
        gl.drawElements(gl.TRIANGLES, mesh.bonnet, mesh.indexType, offset);
      } else gl.drawElements(gl.TRIANGLES, mesh.count, mesh.indexType, 0);
      if (bent) gl.uniform1i(program.at("folded"), 0);
    }
    if (hasMirrorGlass) {
      // Composite the outward faces after the opaque mirror scene.
      // Keep the signed inverse range of the subject in alpha.
      gl.enable(gl.BLEND);
      gl.enable(gl.CULL_FACE);
      gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE);
      this.#drawAll(bit, pass, view, viewer, lamp, false, true);
      gl.disable(gl.CULL_FACE);
      gl.disable(gl.BLEND);
    }
  }

  // Build two independent height fields. An overhead camera may
  // see both in a single frame. All five profiles use millimetres.
  #rainFilm(sheet: Target, rear: boolean): void {
    const gl = this.#gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, sheet.frame);
    gl.viewport(0, 0, sheet.width, sheet.height);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE);
    const layer = (name: string, program: Program) => {
      gl.useProgram(program.program);
      gl.uniform2f(program.at("sheet_size"), sheet.width, sheet.height);
      this.#drawLoose(rear ? "rear-" + name : name, program, gl.TRIANGLE_STRIP, true);
    };
    layer("film", this.#program("film", streakVertex, streakFragment));
    layer("streams", this.#program("streams", streamVertex, streamFragment));
    layer("ridges", this.#program("ridges", ridgeVertex, ridgeFragment));
    layer("impacts", this.#program("impacts", impactVertex, impactFragment));
    layer("drops", this.#program("beads", beadVertex, beadFragment));
    gl.disable(gl.BLEND);
  }

  #drawLoose(name: string, program: Program, shape: number, copies: boolean): void {
    const gl = this.#gl;
    const kept = this.#loose.get(name);
    if (!kept?.count) return;
    gl.useProgram(program.program);
    gl.bindVertexArray(kept.array);
    if (kept.indices)
      gl.drawElementsInstanced(gl.TRIANGLES, kept.indices, gl.UNSIGNED_BYTE, 0, kept.count);
    else if (copies)
      gl.drawArraysInstanced(
        shape,
        0,
        name === "film" || name === "rear-film" ? 26 : name === "sheets" ? 18 : 4,
        kept.count,
      );
    else gl.drawArrays(shape, 0, kept.count);
  }

  // Render both instruments once. The shoulder lens needs them for
  // the depth-tested interior, the driver for the native-size cabin.
  #drawDisplays(): void {
    const gl = this.#gl;
    const target = this.#displays;
    const flat = this.#program("flat", flatVertex, flatFragment);
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame);
    gl.viewport(0, 0, target.width, target.height);
    gl.clearColor(0.018, 0.028, 0.042, 1);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    gl.useProgram(flat.program);
    gl.uniform2f(flat.at("screen"), target.width, target.height);
    this.#drawLoose("instruments", flat, gl.TRIANGLE_STRIP, true);
    gl.disable(gl.BLEND);
    this.#bind("instruments", target.textures[0] as WebGLTexture);
    // Keep the original close-up filtering at the wheel. The driver
    // cameras also sample tiny reflected images of the instruments.
    const minify = this.#liveDials ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR;
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, minify);
    if (this.#liveDials) gl.generateMipmap(gl.TEXTURE_2D);
  }

  // By the time the lens sees the dashboard, all six puddle views
  // have been sampled. Reuse their colour and depth at half the atlas
  // dimensions. The eye is focused on the road, well beyond the glass.
  #scuttle(depth: number): void {
    const gl = this.#gl;
    const target = this.#reflections;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame);
    gl.depthMask(true);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    const id = SHELL + this.#chassis;
    const range = this.#sections.get(id);
    const mesh = this.#meshes.get(id);
    if (range && mesh) {
      gl.viewport(0, 0, target.width / 2, target.height / 2);
      gl.enable(gl.DEPTH_TEST);
      const { program, at } = this.#program("scuttle", scuttleVertex, scuttleFragment);
      gl.useProgram(program);
      this.#sendModel(at("model"), 0, false);
      const normal = this.#glassBasis;
      gl.uniform4f(at("glass_plane"), normal[6]!, normal[7]!, normal[8]!, depth);
      gl.uniform3fv(at("uphill"), this.#glassBasis, 3, 3);
      gl.uniform3f(
        at("outline"),
        this.#glass[0]! * 0.001,
        this.#glass[1]! * 0.001,
        this.#glass[2]! * 0.001,
      );
      gl.uniform2fv(at("foot"), this.#condition, 72, 2);
      gl.bindVertexArray(this.#array(mesh, NONE));
      const bytes = mesh.indexType === gl.UNSIGNED_SHORT ? 2 : 4;
      gl.drawElements(gl.TRIANGLES, range.count, mesh.indexType, range.start * bytes);
      gl.disable(gl.DEPTH_TEST);
    }
    gl.depthMask(false);
    this.#bind("sharp", target.textures[0] as WebGLTexture);
    this.#bind("mist", target.textures[1] as WebGLTexture);
  }
  // Run outside the main geometry/lighting pass. It needs the
  // albedo unit for the side window mask, before or after that pass.
  #cabinLight(): void {
    const gl = this.#gl;
    const windows = this.#windows.get(this.#chassis);
    if (!windows) return;
    this.#bind("tints", this.#reveal);
    if (this.#litCar !== this.#chassis) {
      gl.texImage2D(
        gl.TEXTURE_2D,
        0,
        gl.R8,
        SIDE_WIDTH,
        SIDE_HEIGHT,
        0,
        gl.RED,
        gl.UNSIGNED_BYTE,
        windows.side,
      );
      gl.generateMipmap(gl.TEXTURE_2D);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      // The pane geometry and all sampler assignments survive program
      // switches. Update them only when we change cars.
      const cabin = this.#program("cabin", cabinVertex, cabinFragment);
      for (const { program, at } of [this.#surface(4, ""), cabin]) {
        gl.useProgram(program);
        gl.uniform1i(at("reveal"), unit("tints"));
        gl.uniform3fv(at("screens[0]"), windows.screens);
        gl.uniform2fv(at("rake"), windows.rake);
      }
      gl.uniform1i(cabin.at("incident"), unit("from"));
    }
    const { at } = this.#pass(this.#volume, "cabin light", cabinLight);
    if (this.#litCar !== this.#chassis) {
      gl.uniform4fv(at("panes[0]"), windows.samples);
      gl.uniform1i(at("reveal"), unit("tints"));
      gl.uniform3fv(at("screens[0]"), windows.screens);
      gl.uniform2fv(at("rake"), windows.rake);
      this.#litCar = this.#chassis;
    }
    gl.uniform3f(at("wheel"), this.#seat, this.#rpm, this.#limiter);
    this.#cover();
    this.#bind("from", this.#volume.textures[0]!, gl.TEXTURE_2D_ARRAY);
  }
  #rainOnCars(eye: V3, inside: boolean): void {
    const gl = this.#gl;
    const { program, at } = this.#program("rebound", rebound, fallFragment, "REBOUND");
    gl.useProgram(program);
    gl.uniform1i(at("profile_top"), unit("opens"));
    for (const { mesh, model, passes, badge } of this.#draws) {
      if (!(passes & SEEN)) continue;
      const panel = this.#panels.get(mesh);
      if (!panel) continue;
      const p = model * 24 + 9;
      const dx = this.#models[p]! - eye[0],
        dy = this.#models[p + 1]! - eye[1],
        dz = this.#models[p + 2]! - eye[2];
      if (dx * dx + dy * dy + dz * dz > 144) continue;
      // The ambient occlusion pass is done. Reuse its texture unit for
      // the height of the roof, boot and bonnet at each impact point.
      this.#bind("opens", panel);
      this.#sendModel(at("previous_body"), model, true);
      gl.uniform1i(at("vehicle"), model / FRAMES_PER_CAR);
      gl.uniform1f(at("number"), badge >>> 24);
      gl.uniform1i(at("inside_car"), Number(inside && model === 0));
      // Three beads per 125 mm square over a 2.0 × 4.75 m footprint.
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, 16 * 38 * 3);
    }
  }

  #cabin(head: Float32Array, width: number, height: number): void {
    const gl = this.#gl;
    this.#drawDisplays();
    this.#cabinLight();
    // Pack the driver's depth view and the sun's view side by side.
    // These are in millimetres. Neither needs the road's kilometre range.
    const { frame, height: tile } = this.#cabinDepth;
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
    gl.depthMask(true);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    gl.enable(gl.DEPTH_TEST);
    const depth = this.#program("cabin depth", cabinVertex, "void main() {}", "CABIN_DEPTH");
    gl.viewport(0, 0, tile * 2, tile);
    this.#cabinMeshes(head, width, height, depth, false);
    gl.viewport(tile * 2, 0, tile, tile);
    this.#cabinMeshes(head, width, height, depth, true);

    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, width, height);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    this.#cabinMeshes(
      head,
      width,
      height,
      this.#program("cabin", cabinVertex, cabinFragment),
      false,
    );
    gl.disable(gl.DEPTH_TEST);
  }

  #cabinMeshes(
    head: Float32Array,
    width: number,
    height: number,
    { program, at }: Program,
    fromSun: boolean,
  ): void {
    const gl = this.#gl;
    gl.useProgram(program);
    gl.uniform1i(at("fromSun"), Number(fromSun));
    // Use the road camera's lens at the display resolution.
    gl.uniform1f(at("cabinFocal"), (height * 0.5) / (head[7] ?? 0.61));
    gl.uniform2f(at("viewport"), width, height);
    gl.uniform4fv(at("driver"), head.subarray(28, 32));
    gl.uniform2f(at("cluster"), this.#seat, this.#limiter);
    gl.uniform2fv(at("rearCentre"), this.#rearCentres, this.#chassis * 2, 2);
    gl.uniform1f(at("handwheel"), this.#condition[0]!);
    gl.uniform4fv(at("grips"), this.#condition, GRIPS, 4);
    gl.uniform4fv(at("gaze"), this.#condition, GAZE, 4);
    gl.uniform4fv(at("pedals"), this.#condition, PEDALS, 4);
    gl.uniform2fv(at("shoes"), this.#condition, SHOES, 2);
    gl.uniform4fv(at("gears"), this.#condition, 24, 4);
    gl.uniform1i(at("columnShift"), Number(this.#chassis === 5));
    gl.uniform1i(at("chassis"), this.#chassis);
    gl.uniform1f(at("breath"), this.#breaths[0]!);
    gl.uniform3fv(at("motion"), head.subarray(36, 39));
    gl.uniformMatrix3fv(at("basis"), false, [
      ...head.subarray(8, 11),
      ...head.subarray(12, 15),
      ...head.subarray(16, 19),
    ]);
    for (const id of [
      SHELL + this.#chassis,
      OCCUPANT,
      PANEL,
      CLUSTER + this.#chassis,
      STEERING,
      HUB + this.#chassis,
      MIRRORS + this.#chassis,
      SURROUND + this.#chassis,
    ]) {
      const surround = id === SURROUND + this.#chassis;
      if (surround && !this.enclosed) continue;
      const mesh = this.#meshes.get(id);
      if (!mesh) continue;
      const range = this.#sections.get(id);
      // The shell and occupant reuse their existing index buffers.
      // Keep the outer body, cage and driver's head out of view.
      if ((id === OCCUPANT || id === SHELL + this.#chassis) && !range) continue;
      gl.uniform1i(at("interior"), Number(surround || range !== undefined));
      gl.uniform1i(at("inPanel"), Number(id === PANEL || id === CLUSTER + this.#chassis));
      gl.uniform1i(at("steering"), Number(id === STEERING || id === HUB + this.#chassis));
      gl.bindVertexArray(this.#array(mesh, NONE));
      const first = range?.start ?? 0;
      const bytes = mesh.indexType === gl.UNSIGNED_SHORT ? 2 : 4;
      gl.drawElements(
        gl.TRIANGLES,
        (range?.end ?? mesh.count) - first,
        mesh.indexType,
        first * bytes,
      );
    }
  }

  #reflection(at: V3, right: V3, top: V3, back: V3, wide: number, high: number): void {
    const gl = this.#gl;
    // The sky first, then everything that stands before it.
    gl.disable(gl.DEPTH_TEST);
    const backdrop = this.#program(
      "backdrop",
      screen,
      `in vec2 uv; uniform mat3 face_turn; uniform samplerCube heaven;
        uniform sampler2D clouds;
        layout(location = 0) out vec4 light;
        void main() {
          vec3 d = normalize(face_turn * vec3(uv * 2.0 - 1.0, 1.0));
          vec3 sky = under_clouds(textureLod(heaven, d, 1.0).rgb, d);
          light = vec4(stratus(sky, sky, d, 60000.0, clouds), 0.0);
        }`,
    );
    gl.useProgram(backdrop.program);
    gl.uniformMatrix3fv(backdrop.at("face_turn"), false, [
      ...right.map((value) => value * wide),
      ...top.map((value) => value * high),
      ...back.map((value) => -value),
    ]);
    this.#cover();
    gl.enable(gl.DEPTH_TEST);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    this.#drawAll(MIRRORED, "OUTSIDE MIRROR", lensOf(right, top, back, wide, high), at);
  }

  // A single rear-facing view for the driving mirrors. Keep the driver's
  // right on the right, with a slight downward tilt to see the road. Use
  // the car's pose so looking into a corner leaves the mirror pointing aft.
  #drawRearview(at: V3): void {
    const gl = this.#gl;
    const target = this.#rearview;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame);
    gl.viewport(0, 0, target.width, target.height);
    const m = this.#models;
    const right: V3 = [-m[0]!, -m[1]!, -m[2]!];
    const back = unitLong([m[6]! + 0.044 * m[3]!, m[7]! + 0.044 * m[4]!, m[8]! + 0.044 * m[5]!]);
    // The rear-view image reverses winding. Keep the outside of
    // the nearest pane, just as on the six right-handed cube faces.
    gl.cullFace(gl.FRONT);
    this.#reflection(at, right, cross(right, back), back, 1.15, 0.23);
    gl.cullFace(gl.BACK);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    this.#bind("rearview", target.textures[0] as WebGLTexture);
    gl.generateMipmap(gl.TEXTURE_2D);
  }

  // Six independently aimed cameras in a single texture. Keep only the
  // closed body and wheels. The light pass uses the depth of the nearest
  // painted surface to correct the reflection when waves bend a ray.
  #roadMirrors(eye: V3): void {
    const gl = this.#gl;
    this.#roadViews.fill(0);
    const target = this.#reflections;
    const active = this.#draws.some((draw) => draw.passes & REFLECTED);
    if (active) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame);
      gl.clearColor(0, 0, 0, 0);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      this.#drawAll(REFLECTED, "OUTSIDE MIRROR", undefined, eye);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    }
    // Reuse two units whose colour passes begin after lighting.
    this.#bind("fresh", target.textures[0] as WebGLTexture);
    if (active) gl.generateMipmap(gl.TEXTURE_2D);
    this.#bind("mist", target.textures[1] as WebGLTexture);
  }

  #drawMirror(at: V3, sides: number): void {
    const gl = this.#gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.#mirrorFrame);
    gl.viewport(0, 0, this.#mirrorSize, this.#mirrorSize);
    for (let n = 0; n < sides; n++) {
      const side = this.#mirrorSide;
      this.#mirrorSide = (side + 1) % 6;
      const [right, top, middle] = SIDES[side] as [V3, V3, V3];
      const back: V3 = [-middle[0], -middle[1], -middle[2]];
      gl.framebufferTexture2D(
        gl.FRAMEBUFFER,
        gl.COLOR_ATTACHMENT0,
        gl.TEXTURE_CUBE_MAP_POSITIVE_X + side,
        this.#mirror,
        0,
      );
      this.#reflection(at, right, top, back, 1, 1);
      captureFace(this.#blockData, side, at);
      this.#mirrorDone++;
    }
    // Smaller copies are blurrier, which is what rough paint reflects.
    this.#bind("mirror", this.#mirror, gl.TEXTURE_CUBE_MAP);
    gl.generateMipmap(gl.TEXTURE_CUBE_MAP);
  }

  // A record is a drawing reference, never a rival. Keep its transforms
  // out of the participant list, the light block and the motion history.
  reference(words: Uint32Array): void {
    if (words.length === this.#best.length)
      this.#best.set(new Float32Array(words.buffer, words.byteOffset, words.length));
    if (!this.#reference && words[0]) {
      // Only a second descent needs this tile. Allocate it and compile
      // the programs during the countdown, before the clock runs.
      const gl = this.#gl;
      const side = this.#weak ? 256 : 512;
      this.#reference = this.#target(side, side, [gl.RGBA8, gl.DEPTH_COMPONENT24]);
      this.#program("ghost", ghostVertex, ghostFragment);
      this.#program("compare", screen, compareFragment);
    }
  }

  #drawReference(target: Target, eye: V3): void {
    const tile = this.#reference;
    const record = this.#best;
    if (!tile || !record[0]) return;
    const body = this.#meshes.get(record[1]!);
    const wheels = this.#meshes.get(record[2]!);
    if (!body || !wheels) return;

    const models = record.subarray(GHOST_DATA);
    const opacity = ghostOpacity(record, this.#models, eye);
    if (opacity < 0.01) return;
    const area = paneArea(
      body.bounds,
      this.#blockData.subarray(32, 48),
      models,
      0,
      eye,
      this.#width,
      this.#height,
      110,
    );
    if (!area) return;
    const [x, y, w, h] = area;
    const width = Math.min(tile.width, 2 * w),
      height = Math.min(tile.height, 2 * h);
    const gl = this.#gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, tile.frame);
    gl.viewport(0, 0, width, height);
    gl.depthMask(true);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.enable(gl.DEPTH_TEST);
    const shell = this.#program("ghost", ghostVertex, ghostFragment);
    gl.useProgram(shell.program);
    gl.uniform4f(shell.at("crop"), x, y, w, h);
    gl.uniformMatrix4x3fv(shell.at("pose[0]"), false, models);
    gl.uniform1f(shell.at("braking"), record[3]!);
    gl.uniform1i(shell.at("stacked"), record[9]!);
    const part = (mesh: Mesh | undefined, first: number, instances = 1, count = mesh?.count) => {
      if (!mesh || !count) return;
      gl.uniform1i(shell.at("first"), first);
      gl.bindVertexArray(this.#array(mesh, NONE));
      gl.drawElementsInstanced(gl.TRIANGLES, count, mesh.indexType, 0, instances);
    };
    // Omit the crew and all driver-local rigging. The glass closes
    // the cabin. It only contributes one translucent layer.
    part(body, 0, 1, body.cabin?.exterior ?? this.#sections.get(record[1]!)?.exterior);
    if (record[6]) part(this.#meshes.get(record[6]), 0);
    part(wheels, 1, 4);
    if (record[7] && record[8]) {
      // Match the live draw. The slotted 601 drums spin on the rim
      // frames, leaving the steering knuckles available to the tyres.
      const first = record[7] === TRABANT_DRUM ? 1 : 5;
      part(this.#meshes.get(record[7]), first, 2);
      part(this.#meshes.get(record[8]), first + 2, 2);
    }
    gl.disable(gl.DEPTH_TEST);
    gl.depthMask(false);

    this.#bind("fresh", tile.textures[0]!);
    const blend = this.#pass(target, "compare", compareFragment);
    gl.viewport(x, y, w, h);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.uniform2f(blend.at("portion"), width / tile.width, height / tile.height);
    gl.uniform1f(blend.at("opacity"), opacity);
    this.#cover();
    gl.disable(gl.BLEND);
    gl.viewport(0, 0, target.width, target.height);
  }
  #rain(eye: V3, inside: boolean, still?: Matrix): void {
    const gl = this.#gl;
    const rain = this.#program("fall", fall, fallFragment);
    gl.useProgram(rain.program);
    gl.enable(gl.BLEND);
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE);
    const drops = Math.ceil((this.#weak ? 3840 : 9600) * (this.#blockData[284]! + 0.06));
    gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, drops);
    if (!this.#weak) this.#rainOnCars(eye, inside);
    if (inside) {
      // The wet door is fixed to the car. Reusing the rain pass's
      // sharp frame here keeps the trees' motion vectors off the beads.
      // A still photograph already has its own subpixel projection.
      if (still) this.#sendFrame({ lens: still, unlens: inverse(still) });
      gl.enable(gl.CULL_FACE);
      gl.cullFace(gl.FRONT);
      this.#drawAll(DOORS, still ? "LIVE" : "", undefined, eye);
      gl.cullFace(gl.BACK);
      gl.disable(gl.CULL_FACE);
    }
    gl.disable(gl.BLEND);
  }

  get body(): Float32Array {
    return this.#models.subarray(0, 12);
  }

  // Downsample the visible subjects once, at the end of the drag.
  // Never interpolate a marker across the silhouette of the wheel.
  #subjectDepth(subject: Subject, gbuffer: Target): number | undefined {
    const gl = this.#gl;
    const { frame, width, height } = this.#autofocus;
    gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, frame);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, gbuffer.frame);
    gl.readBuffer(gl.COLOR_ATTACHMENT2);
    gl.blitFramebuffer(
      0,
      0,
      gbuffer.width,
      gbuffer.height,
      0,
      0,
      width,
      height,
      gl.COLOR_BUFFER_BIT,
      gl.NEAREST,
    );
    gl.readBuffer(gl.COLOR_ATTACHMENT0);
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
    const pixels = new Float32Array(width * height * 4);
    gl.readPixels(0, 0, width, height, gl.RGBA, gl.FLOAT, pixels);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return subjectDepth(subject, pixels);
  }

  // Only a tap needs the water mask. Read the four height texels
  // bracketing the ray so even a bead smaller than a pixel can win.
  #wetAt(x: number, y: number): boolean {
    const gl = this.#gl;
    const film = this.#droplets;
    const ix = Math.floor(film.width * 0.5 + x - 0.5);
    const iy = Math.floor(y - 0.5);
    if (ix < 0 || iy < 0 || ix + 1 >= film.width || iy + 1 >= film.height) return false;
    const water = new Uint8Array(16);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, film.frame);
    gl.readPixels(ix, iy, 2, 2, gl.RGBA, gl.UNSIGNED_BYTE, water);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    // Ignore the thin veil left behind by a wiper.
    return Math.max(water[0]!, water[4]!, water[8]!, water[12]!) >= 9;
  }

  // Read a single reverse depth when the photographer taps a subject.
  // Alpha survives the HDR average so a dim background and a headlamp
  // at the same distance focus identically.
  rangeAt(u: number, v: number, subject?: FocusTarget): number {
    const target = this.#pasts[this.#frame & 1];
    if (!target) return 5;
    if ((subject === "eyes" || subject === "gloves") && this.#focusSample && this.#gbuffer) {
      const z = this.#subjectDepth(subject, this.#gbuffer);
      if (z !== undefined) return z;
    }
    const gl = this.#gl;
    const x = Math.max(0, Math.min(target.width - 1, Math.floor(u * target.width)));
    const y = Math.max(0, Math.min(target.height - 1, Math.floor((1 - v) * target.height)));
    const pixel = new Float32Array(4);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, target.frame);
    gl.readPixels(x, y, 1, 1, gl.RGBA, gl.FLOAT, pixel);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    const scene = focusDistance(pixel[3]!);
    if ((subject === "glass" || subject === "drop") && this.#liveDials) {
      const pane = onGlass(this.#centreMap, this.#toGlass, this.#glass, u, v);
      if (
        pane &&
        pane.depth <= scene + 0.005 &&
        (subject === "glass" || this.#wetAt(pane.x, pane.y))
      )
        return pane.depth;
    }
    return scene;
  }

  #windshield(head: Float32Array, at: Program["at"], depth: number): void {
    const gl = this.#gl;
    gl.uniform4fv(at("driver"), head.subarray(28, 32));
    gl.uniform1f(at("to_glass"), depth);
    gl.uniformMatrix3fv(at("panel_basis"), false, this.#glassBasis);
    gl.uniformMatrix3fv(at("panel_view"), false, this.#glassMap);
    gl.uniform3fv(at("outline"), this.#glass);
    gl.uniform1i(at("pad_depth"), unit("mist"));
  }

  paint(head: Float32Array, screenWidth: number, screenHeight: number, photo?: Exposure): void {
    const gl = this.#gl;
    const [gbuffer, paint, open, lit, air, sharp] = [
      this.#gbuffer,
      this.#paint,
      this.#open,
      this.#lit,
      this.#air,
      this.#sharp,
    ];
    if (!gbuffer || !paint || !open || !lit || !air || !sharp) return;
    const three = (i: number): V3 => [head[i] ?? 0, head[i + 1] ?? 0, head[i + 2] ?? 0];
    const cut = head[2] === 1 || !this.#before;
    // Reflections sample the previous colour buffer from frame two
    // onward. Forget it on lens changes as well as a fresh start.
    this.#frame = cut ? 1 : this.#frame + 1;
    const centre = three(4);
    const [right, upward, back] = [three(8), three(12), three(16)];
    const high = head[7] ?? 0.5;
    this.#focal = this.#height / (2 * high);
    if (cut) {
      this.#reduced.fill(0);
      this.#lastDrivers.fill(0);
      this.#lastPanels.set(this.#condition.subarray(FOLDS, SIGHT));
    }
    const wide = head[11] ?? 0.8;
    const car = three(20);
    const sun = unitLong(three(24));
    const nudge = [
      (halton((this.#frame % 16) + 1, 2) * 2 - 1) / this.#width,
      (halton((this.#frame % 16) + 1, 3) * 2 - 1) / this.#height,
    ];
    const sample =
      photo &&
      through(this.#frame - 1, photo, centre, right, upward, wide, high, this.#width, this.#height);
    const eye = sample?.eye ?? centre;
    const still = lensOf(right, upward, back, wide, high, sample?.shift);
    const lens = cut || photo ? still : lensOf(right, upward, back, wide, high, nudge);
    // Where the last eye saw a place that is measured from this one.
    const shift = new Float64Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
    const last = cut || photo || !this.#before ? { lens: still, eye } : this.#before;
    eye.forEach((value, i) => {
      shift[12 + i] = value - (last.eye[i] ?? 0);
    });
    const before = times(last.lens, shift);
    this.#before = { lens: still, eye };

    // Each ring of shadow is a box around a ball ahead of the eye. It moves by
    // whole texels, or edges would crawl.
    const across = unitLong(cross([0, 1, 0], sun));
    const over = cross(sun, across);
    // When all six cars are still, only wind and reflected clouds can
    // change the probe or shadows. Check the whole fleet, including pitch
    // and brake lights, so even a parked driver sees moving rivals.
    const time = head[15] ?? 0;
    breathing(this.#breaths, time);
    const lamps = this.#blockData.subarray(172, 220);
    const breeze = time - this.#lastSkyTime >= 0.12;
    const refresh =
      cut ||
      breeze ||
      lamps.some((x, i) => Math.abs(x - this.#lastLighting[i]!) > 0.001) ||
      this.#reverse.some((x, i) => Math.abs(x - this.#lastLighting[48 + i]!) > 0.001);
    if (refresh) {
      this.#lastSkyTime = time;
      this.#lastLighting.set(lamps);
      this.#lastLighting.set(this.#reverse, 48);
    }
    const redraw: boolean[] = [];
    const suns = RINGS.map((radius, ring) => {
      const target = eye.map((value, i) => value - (back[i] ?? 0) * radius * 0.78) as V3;
      const prior = this.#shadowCentres[ring];
      // The far cascade mostly covers trees. Stagger its update with
      // the middle one on smaller cards. A fast pan forces a new map.
      const stride = ring === 2 ? (this.#weak ? 4 : 2) : ring === 1 && this.#weak ? 2 : 1;
      const changed =
        !prior || target.some((x, i) => Math.abs(x - (prior[i] ?? 0)) > radius * 0.09);
      const due = cut || breeze || changed || (refresh && (this.#frame + ring) % stride === 0);
      redraw.push(due);
      // The centre belongs to the stored texture. The eye is always
      // this frame's eye, even when reusing the map.
      const middle = !due && prior ? prior : target;
      this.#shadowCentres[ring] = middle;
      const texel = (radius * 2) / this.#shadowSize;
      const snap = (value: number) => Math.round(value / texel) * texel;
      const x = dot(eye, across) - snap(dot(middle, across));
      const y = dot(eye, over) - snap(dot(middle, over));
      const z = dot(eye, sun) - dot(middle, sun);
      const m = new Float64Array(16);
      for (let c = 0; c < 3; c++) {
        m[c * 4] = (across[c] ?? 0) / radius;
        m[c * 4 + 1] = (over[c] ?? 0) / radius;
        m[c * 4 + 2] = -(sun[c] ?? 0) / 450;
      }
      m[12] = x / radius;
      m[13] = y / radius;
      m[14] = -z / 450;
      m[15] = 1;
      return m;
    });
    // All six views share one depth layer. Keep the beam matrices
    // relative to this eye even when a stationary depth map is reused.
    const fleet = this.#blockData.subarray(172, 268);
    const beams = BEAM_SLOTS.map((i) => {
      const matrix = beamView(fleet, i, eye, this.#mounts);
      this.#blockData.set(matrix, i === 0 ? 268 : 288 + 16 * (i - 1));
      return matrix;
    });
    const lights = this.#blockData.subarray(368, 380);
    const nearPark =
      Math.hypot(lights[8]! - eye[0], lights[9]! - eye[1], lights[10]! - eye[2]) < 72;
    lights[11] = nearPark ? 1 : 0;
    const floods = nearPark
      ? [0, 1].map((i) => {
          const matrix = workView(lights, i, eye);
          this.#blockData.set(matrix, 380 + i * 16);
          return matrix;
        })
      : [];
    const mood = [head[19] ?? 1, 6, head[23] ?? 0.5, (head[27] ?? 0.1) * 2 ** (photo?.ev ?? 0)];
    const about = {
      lens,
      unlens: inverse(lens),
      still,
      before,
      suns,
      eye,
      time,
      lights: head[39] ?? 0,
      sun,
      dt: head[3] ?? 0.016,
      mood,
    };

    gl.disable(gl.BLEND);
    gl.enable(gl.DEPTH_TEST);
    gl.depthMask(true);

    probePlane(this.#blockData, this.#footprints, this.#models, car);

    this.#sendFrame(about);

    // What the sun sees.
    gl.enable(gl.POLYGON_OFFSET_FILL);
    gl.polygonOffset(1.6, 2);
    const sunward = eye.map((value, i) => value + (sun[i] ?? 0) * 4000) as V3;
    gl.viewport(0, 0, this.#shadowSize, this.#shadowSize);
    RINGS.forEach((_, ring) => {
      if (!redraw[ring]) return;
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.#shadowFrames[ring] ?? null);
      gl.clear(gl.DEPTH_BUFFER_BIT);
      this.#drawAll(SHADOW[ring] ?? 0, "OUTSIDE SHADOW", suns[ring], sunward);
    });
    if (refresh) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.#shadowFrames[3] ?? null);
      gl.clear(gl.DEPTH_BUFFER_BIT);
      beams.forEach((beam, i) => {
        const k = i * 4;
        if (
          i > 0 &&
          Math.hypot(fleet[k]! - eye[0], fleet[k + 1]! - eye[1], fleet[k + 2]! - eye[2]) > 74
        )
          return;
        gl.viewport(...beamTile(i, this.#shadowSize));
        this.#drawAll(HEADLIGHT, "OUTSIDE SHADOW", beam, car, i);
      });
      floods.forEach((flood, i) => {
        gl.viewport(...workTile(i, this.#shadowSize));
        this.#drawAll(HEADLIGHT, "OUTSIDE SHADOW", flood, car);
      });
    }
    gl.disable(gl.POLYGON_OFFSET_FILL);

    // What the paint reflects, two sides of the cube a frame. All six after a cut.
    if (refresh) {
      this.#mirrorAt = car;
      // The sun maps are centred on the camera. Translate their input
      // from the capture origin before looking up the shadow at a root.
      this.#sendFrame({ eye: car, suns: suns.map((m) => shiftLens(m, eye, car)) });
      const inSeat = head[28] === 1;
      if (inSeat) this.#drawRearview(car);
      // The cockpit needs a sharp view behind it every moving frame.
      // Let the rougher reflections on the dash and bonnet refresh in turn.
      if (cut || this.#mirrorDone < 6) this.#drawMirror(car, 6);
      else if (!inSeat) this.#drawMirror(car, this.#weak ? 1 : 2);
      else if (!this.#weak || this.#frame % 2 === 0) this.#drawMirror(car, 1);
      this.#sendFrame(about);
    }

    // Frozen exposures look into the live wave field at its last
    // world origin. Moving the lens must never scroll or clear it.
    if (!photo) this.#pools(eye, time);
    this.#roadMirrors(eye);

    // Only the nearest cabin shares the probe, the active dash and
    // the driver's window layout. Fade back to the world lighting
    // before omitting the field on a distant trackside shot.
    const range = Math.hypot(car[0] - eye[0], car[1] - eye[1], car[2] - eye[2]);
    this.#crew = head[28] === 1 ? 0 : Math.min(1, Math.max(0, (11 - range) / 5));
    this.#liveDials = head[28] === -1;
    this.#focusSample = this.#liveDials && !!photo && cut;
    if (this.#crew > 0) {
      this.#rpm = head[30]!;
      gl.disable(gl.DEPTH_TEST);
      if (this.#liveDials) this.#drawDisplays();
      if (!photo || cut) this.#cabinLight();
      gl.enable(gl.DEPTH_TEST);
    }
    // What every pixel is made of.
    gl.bindFramebuffer(gl.FRAMEBUFFER, gbuffer.frame);
    gl.viewport(0, 0, this.#width, this.#height);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    // The geometry pass borrows the tint unit for the window mask.
    // Always detach last frame's colour before drawing into it.
    this.#bind("tints", this.#reveal);
    this.#drawAll(SEEN, "", undefined, eye);
    this.#drawLoose(
      "gravel",
      this.#program("gravel", gravelVertex, gravelFragment),
      gl.TRIANGLES,
      true,
    );

    this.#drawLoose(
      "fallen",
      this.#program("fallen", fallenVertex, fallenFragment),
      gl.TRIANGLES,
      true,
    );

    // Rubber on the road.
    gl.bindFramebuffer(gl.FRAMEBUFFER, paint.frame);
    gl.enable(gl.BLEND);
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE);
    gl.depthMask(false);
    gl.enable(gl.POLYGON_OFFSET_FILL);
    gl.polygonOffset(-2, -4);
    this.#drawLoose("skids", this.#program("skid", skidVertex, skidFragment), gl.TRIANGLES, false);
    gl.disable(gl.POLYGON_OFFSET_FILL);
    gl.disable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);

    const [tints, faces, drift, depths] = gbuffer.textures as [
      WebGLTexture,
      WebGLTexture,
      WebGLTexture,
      WebGLTexture,
    ];
    this.#bind("tints", tints);
    this.#bind("faces", faces);
    this.#bind("drift", drift);
    this.#bind("depths", depths);
    const first = (target: Target) => target.textures[0] as WebGLTexture;
    const [older, newer] = (this.#frame & 1 ? this.#pasts : this.#pasts.toReversed()) as [
      Target,
      Target,
    ];
    this.#bind("past", first(older));

    if (this.#wetFront) this.#rainFilm(this.#droplets, false);
    if (this.#wetRear && this.#backlight) this.#rainFilm(this.#backlight, true);

    this.#pass(open, "ao", ao);
    this.#cover();
    this.#bind("opens", first(open));
    // Match each half-size air sample with the depth already stored
    // by the visibility pass. The sharp image is only needed after TAA.
    this.#pass(air, "mist", mist);
    this.#cover();
    // Integrate light only inside each pair of cones. Add scattered
    // energy and leave the computed mist transmittance in alpha intact.
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE);
    const cones = this.#program("beams", beamVertex, beamFragment);
    gl.useProgram(cones.program);
    gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, nearPark ? 14 : 12);
    gl.disable(gl.BLEND);
    this.#bind("sharp", first(air));
    const lighting = this.#pass(lit, "light", light, lightVertex);
    gl.uniform1i(lighting.at("incident"), unit("from"));
    gl.uniform1f(lighting.at("cabin_weight"), this.#crew);
    gl.uniform1i(lighting.at("volume"), unit("sharp"));
    gl.uniform4fv(lighting.at("light_size[0]"), this.#lightSize);
    gl.uniform4fv(lighting.at("lamp_pair[0]"), this.#lampPairs);
    gl.uniform4fv(lighting.at("footprints[0]"), this.#footprints);
    gl.uniform1i(lighting.at("car_image"), unit("fresh"));
    gl.uniform1i(lighting.at("car_depth"), unit("mist"));
    gl.uniformMatrix4fv(lighting.at("road_views[0]"), false, this.#roadViews);
    this.#cover();

    // The first copy backs the beads on the exit pane. Keep the
    // rectangles for the second copy. Interior cameras see only one
    // sheet of their own car, including the dedicated driving view.
    const insideGlass = head[28] === -1;
    const exits = this.#exits;
    exits.length = 0;
    if (!this.#weak) {
      this.#bind("sharp", first(sharp));
      for (const draw of this.#draws) {
        if (!(draw.passes & GLAZING)) continue;
        const mesh = this.#meshes.get(draw.mesh);
        if (!mesh) continue;
        const slot = draw.model / FRAMES_PER_CAR;
        const area = paneArea(
          (mesh.cabin ? this.#meshes.get(draw.mesh - 6)?.bounds : undefined) ?? mesh.bounds,
          this.#blockData,
          this.#models,
          slot,
          eye,
          this.#width,
          this.#height,
        );
        if (!area) continue;
        const [x, y, w, h] = area;
        gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, x, y, x, y, w, h);
        if (!mesh.cabin && !(insideGlass && slot === 0)) exits[slot] = area;
      }
    }

    // With the road reflections resolved, this sampler is available
    // until the motion pass. Windows still read the sharp scene.
    if (this.#wetRear && this.#backlight) this.#bind("fresh", first(this.#backlight));
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    gl.enable(gl.CULL_FACE);
    if (exits.length) {
      // Draw the far side first. Its colour, heater wires and rain
      // now sit behind the nearer drops. Opaque depth still masks
      // the back window where a seat or a pillar blocks the view.
      gl.cullFace(gl.FRONT);
      this.#drawAll(GLAZING, "EXIT", undefined, eye);
      gl.cullFace(gl.BACK);
      this.#bind("sharp", first(sharp));
      for (const area of exits) {
        if (!area) continue;
        const [x, y, w, h] = area;
        gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, x, y, x, y, w, h);
      }
    }
    this.#drawAll(GLAZING, "", undefined, eye, -1, insideGlass);
    gl.cullFace(gl.BACK);
    gl.disable(gl.CULL_FACE);
    this.#drawLoose(
      "sheets",
      this.#program("sheets", sheetVertex, sheetFragment),
      gl.TRIANGLE_STRIP,
      true,
    );
    this.#drawLoose("jets", this.#program("jets", jetVertex, jetFragment), gl.TRIANGLE_STRIP, true);
    this.#drawLoose(
      "aerosol",
      this.#program("aerosol", aerosolVertex, aerosolFragment),
      gl.TRIANGLE_STRIP,
      true,
    );
    const puffs = this.#program("puff", puffVertex, puffFragment);
    gl.useProgram(puffs.program);
    gl.uniform3fv(puffs.at("right"), right);
    gl.uniform3fv(puffs.at("up"), upward);
    this.#drawLoose("puffs", puffs, gl.TRIANGLE_STRIP, true);
    const bulbs = this.#program("lamps", lampVertex, lampFragment);
    gl.useProgram(bulbs.program);
    gl.uniform4fv(bulbs.at("light_size[0]"), this.#lightSize);
    gl.uniform4fv(bulbs.at("lamp_pair[0]"), this.#lampPairs);
    gl.bindVertexArray(this.#empty);
    gl.blendFunc(gl.ONE, gl.ONE);
    gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, (this.#models.length / POSE_STRIDE) * 8);
    gl.disable(gl.BLEND);

    if (photo) {
      // Frozen rain belongs to the same optical sample as the car.
      // Keep a copy to refract without feeding the draw into itself.
      this.#bind("sharp", first(sharp));
      gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 0, 0, lit.width, lit.height);
      this.#rain(eye, head[28] === 1);
    }
    const mounted = sample && this.#liveDials;
    if (mounted) {
      // Refract the sharp world once per pupil position. Accumulating
      // before refraction would leave the water fixed to the sensor.
      const distance = glassView(
        head,
        this.#models,
        this.#condition,
        this.#seat,
        this.#glassMap,
        this.#glassBasis,
        sample,
      );
      if (cut) {
        this.#centreMap.set(this.#glassMap);
        this.#toGlass = distance;
      }
      this.#scuttle(distance);
      this.#bind("bright", first(lit));
      const pane = this.#pass(sharp, "expose glass", glassFragment);
      this.#windshield(head, pane.at, distance);
      this.#cover();
    }
    this.#bind("fresh", first(mounted ? sharp : lit));

    const join = this.#pass(newer, "taa", taa);
    // A single old sample has half the weight on frame two. Increase
    // confidence only as independent subpixel samples accumulate.
    gl.uniform1f(join.at("keep"), photo ? -1 / this.#frame : Math.min(0.93, 1 - 1 / this.#frame));
    this.#cover();

    this.#bind("sharp", first(newer));
    if (!photo) {
      this.#pass(sharp, "blur", blur);
      this.#cover();
      this.#drawReference(sharp, eye);
      // Each moving drop spans a single exposure. Resolve the world
      // first so ghosts of the last shower cannot stick to the road.
      this.#rain(eye, head[28] === 1, still);
    }

    // Bright things glow: halve the picture a few times, and add it up again.
    const resolved = photo ? newer : sharp;
    let from = resolved;
    this.#bloom.forEach((target, i) => {
      this.#bind("from", first(from));
      const { at } = this.#pass(target, "down", down);
      gl.uniform2f(at("texel"), 1 / from.width, 1 / from.height);
      gl.uniform1f(at("first"), i === 0 ? 1 : 0);
      this.#cover();
      from = target;
    });
    // The meter sees the widest bloom level before the upward pass.
    // Read a fresh exposure at a camera cut or for a still photograph.
    const [previous, reading] = this.#meters;
    this.#bind("from", first(from));
    this.#bind("metered", first(previous));
    const iris = this.#pass(reading, "meter", meter);
    gl.uniform1f(iris.at("retention"), cut || photo ? 0 : Math.exp(-(head[3] ?? 0) * 1.6));
    this.#cover();
    this.#meters[0] = reading;
    this.#meters[1] = previous;
    this.#bind("metered", first(reading));
    gl.enable(gl.BLEND);
    gl.blendColor(0, 0, 0, 0.62);
    gl.blendFunc(gl.CONSTANT_ALPHA, gl.ONE_MINUS_CONSTANT_ALPHA);
    for (let i = this.#bloom.length - 2; i >= 0; i--) {
      const target = this.#bloom[i] as Target;
      this.#bind("from", first(from));
      const { at } = this.#pass(target, "up", up);
      gl.uniform2f(at("texel"), 1 / from.width, 1 / from.height);
      this.#cover();
      from = target;
    }
    gl.disable(gl.BLEND);

    let depth = 0;
    const windshield = head[28] !== 0 && !mounted;
    if (windshield) {
      depth = glassView(
        head,
        this.#models,
        this.#condition,
        this.#seat,
        this.#glassMap,
        this.#glassBasis,
      );
      this.#scuttle(depth);
    }
    this.#bind("bright", first(resolved));
    this.#bind("glow_map", first(this.#bloom[0] ?? sharp));
    const { at } = this.#pass(null, "show", viewFragment);
    if (windshield) this.#windshield(head, at, depth);
    else {
      gl.uniform4f(at("driver"), 0, 0, 0, 0);
      gl.uniform1i(at("pad_depth"), unit("mist"));
    }
    gl.uniform1f(at("shade"), 1);
    this.#cover();

    if (head[28] === 1) this.#cabin(head, screenWidth, screenHeight);
    if (photo) return;
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    const flat = this.#program("flat", flatVertex, flatFragment);
    gl.useProgram(flat.program);
    gl.uniform2f(flat.at("screen"), screenWidth, screenHeight);
    this.#drawLoose("flat", flat, gl.TRIANGLE_STRIP, true);
    gl.disable(gl.BLEND);
    rememberDrivers(this.#lastDrivers, this.#condition, this.#breaths);
    this.#lastPanels.set(this.#condition.subarray(FOLDS, SIGHT));
  }
}

export const startDrive: Start = async (
  canvas,
  url,
  { seed, onRest, onFail, onProgress, onRoad, onPhoto, signal: leaving },
) => {
  const context = canvas.getContext("webgl2", {
    antialias: true,
    alpha: false,
    depth: true,
    powerPreference: "high-performance",
  });
  if (!context) throw new Error("no WebGL2");
  const gl = context;
  const painter = new Painter(gl);
  const events = new AbortController();
  const speaker = new Speaker(events.signal);
  const camera = new PhotoCamera(
    canvas,
    (state) => onPhoto?.(state),
    (u, v, subject) => painter.rangeAt(u, v, subject),
  );
  let returning = false;
  let armed = false;
  let returningA = false,
    returningB = false;
  let touchStick = 0;
  let rightFlick = false;
  painter.simplify(events.signal);
  let disposed = false;
  let running = false;
  let frame = 0;

  function close(): void {
    if (disposed) return;
    disposed = true;
    running = false;
    cancelAnimationFrame(frame);
    events.abort();
    if (camera.active) camera.close();
    speaker.dispose();
    gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
  leaving?.addEventListener("abort", close, { once: true });
  const [guest] = await Promise.all([
    loadGuest(url, seed),
    painter.materials(events.signal, onProgress),
  ]).catch((error: unknown) => {
    close();
    throw error;
  });

  const panels = [
    "garage",
    "race",
    "demo",
    "results",
    "replay",
    "finish",
    "school",
    "review",
    "summary",
    "example",
    "slow",
    "replay-half",
  ] as const;
  const contacts = new Map<number, PadSignal>();
  let panel = -1;
  let arrivals = -1;
  let drill = 0;
  let entry = 0;
  let announced = -1;
  let lastCourse = "laps";
  let ghost: boolean | undefined;
  let selection = -1;
  let manual = false;
  let assisted = true;
  let cup = true;
  let ready = false;
  let head = new Float32Array(HEADER);

  function take(reply: Uint32Array<ArrayBuffer>): void {
    let road = 0;
    let standings: Arrival[] | undefined;
    let impacts: Float32Array | undefined;
    let linkage: Float32Array | undefined;
    let duel: RoadStatus["duel"];
    let descent: RoadStatus["descent"];
    ready = reply[0] !== 0;
    head = new Float32Array(reply.slice(0, HEADER).buffer);
    if (!ready) onProgress?.(0.2 + 0.47 * (head[1] ?? 0));
    for (let at = HEADER; at < reply.length;) {
      const kind = reply[at] ?? 0;
      const length = reply[at + 1] ?? 0;
      const body = reply.subarray(at + 2, at + 2 + length);
      if (kind === MESH) painter.mesh(body);
      else if (kind === SECTIONS) painter.sections(body);
      else if (kind === PICTURE) painter.picture(body);
      else if (kind === HERD) painter.herd(body);
      else if (kind === DRAWS) painter.draws(body);
      else if (kind === MODELS) painter.models(body);
      else if (kind === LIGHTS) painter.lights(body);
      else if (kind === WORK_LIGHTS) painter.workLights(body);
      else if (kind === CONDITION) {
        linkage = new Float32Array(body.buffer, body.byteOffset, body.length);
        painter.condition(linkage);
      } else if (kind === PUFFS) painter.loose("puffs", body);
      else if (kind === GRAVEL) painter.loose("gravel", body);
      else if (kind === LEAVES) painter.loose("fallen", body);
      else if (kind === SKIDS) painter.loose("skids", body);
      else if (kind === INSTRUMENTS) painter.loose("instruments", body);
      else if (kind === FLAT) painter.loose("flat", body);
      else if (kind === DROPS) painter.rain(body);
      else if (kind === REAR_BEADS) painter.rearRain(body);
      else if (kind === REAR_RIDGES) painter.loose("rear-ridges", body);
      else if (kind === REAR_TRAILS) painter.loose("rear-film", body);
      else if (kind === REAR_RUNS) painter.loose("rear-streams", body);
      else if (kind === REAR_CROWNS) painter.loose("rear-impacts", body);
      else if (kind === POSTS) painter.posts(body);
      else if (kind === PRESSURE) painter.pressure(body);
      else if (kind === SHEETS) painter.loose("sheets", body);
      else if (kind === JETS) painter.loose("jets", body);
      else if (kind === AEROSOL) painter.loose("aerosol", body);
      else if (kind === RIDGES) painter.loose("ridges", body);
      else if (kind === STREAMS) painter.loose("streams", body);
      else if (kind === IMPACTS) painter.loose("impacts", body);
      else if (kind === FILM) painter.loose("film", body);
      else if (kind === SPLIT) {
        const words = new Float32Array(body.buffer, body.byteOffset, body.length);
        duel = { rival: words[0]!, metres: words[1]!, gap: words[2]! };
      } else if (kind === DESCENT) {
        const words = new Float32Array(body.buffer, body.byteOffset, body.length);
        descent = { metres: words[0]!, previous: words[1]!, gap: words[2]! };
        if (words.length > 3) {
          descent.splits = [];
          for (let i = 3; i + 2 < words.length; i += 3)
            descent.splits.push({ raw: words[i]!, time: words[i + 1]!, previous: words[i + 2]! });
        }
      } else if (kind === REFERENCE) {
        painter.reference(body);
        if (descent) descent.ghost = !!body[0];
      } else if (kind === TIMES) {
        const sheet = new Float32Array(body.buffer, body.byteOffset, body.length);
        road = sheet[0] ?? 0;
        if (sheet.length > 1) {
          standings = [];
          for (let i = 1; i + 5 < sheet.length; i += 6)
            standings.push({
              car: sheet[i] ?? 0,
              road: sheet[i + 1] ?? 0,
              time: sheet[i + 2] ?? 0,
              slides: sheet[i + 3] ?? 0,
              credit: sheet[i + 4] ?? 0,
              final: sheet[i + 5] ?? 0,
            });
        }
      } else if (kind === MARKS) {
        painter.marks(body);
      } else if (kind === STRIKES) {
        impacts = new Float32Array(body.buffer, body.byteOffset, body.length);
      } else if (kind === CUES) {
        const cues = new Float32Array(body.buffer, body.byteOffset, body.length);
        painter.dashboard(cues);
        // Announce a new arrival once, without reading the whole sheet
        // every frame while competitors are still on the road.
        const count =
          descent?.splits?.length ?? standings?.filter((row) => row.road > 0).length ?? -1;
        // The clocks sample every ten metres. Announce only the longer
        // splits so the driver has time to hear each call.
        const course = descent ? "descent" : duel ? "duel" : "laps";
        const split =
          cues[13] !== 1
            ? 0
            : descent
              ? Math.floor(descent.metres / 250)
              : duel
                ? Math.floor(duel.metres / 100)
                : 0;
        if (
          lastCourse !== course ||
          ghost !== descent?.ghost ||
          announced !== split ||
          arrivals !== count ||
          panel !== cues[13] ||
          drill !== cues[36] ||
          entry !== cues[62] ||
          selection !== cues[10] ||
          manual !== (cues[16] === 1) ||
          assisted !== (cues[20] === 1) ||
          cup !== (cues[30] === 1)
        ) {
          arrivals = count;
          lastCourse = course;
          ghost = descent?.ghost;
          announced = split;
          panel = cues[13] ?? 0;
          if (panel !== 1) contacts.clear();
          drill = cues[36] ?? 0;
          entry = cues[62] ?? 0;
          selection = cues[10] ?? 0;
          manual = cues[16] === 1;
          assisted = cues[20] === 1;
          cup = cues[30] === 1;
          const status = panels[panel] ?? "garage";
          onRoad?.({
            panel: status,
            car: selection,
            manual,
            assisted,
            cup,
            ...(duel ? { duel } : {}),
            ...(descent ? { descent } : {}),
            ...(drill > 0
              ? {
                  school: {
                    lesson: drill,
                    entry:
                      entry === 4
                        ? "clipping"
                        : entry === 3
                          ? "tandem"
                          : entry === 2
                            ? "flick"
                            : entry === 1
                              ? "kick"
                              : "open",
                    grade: cues[38] ?? 0,
                    best: cues[39] ?? 0,
                    credit: cues[32] ?? 0,
                  },
                }
              : {}),
            ...(status === "results" || status === "finish"
              ? {
                  result: {
                    place: cues[34] ?? 0,
                    road,
                    ...(standings && !descent ? { times: standings } : {}),
                    time: cues[35] ?? 0,
                    slides: cues[31] ?? 0,
                    credit: cues[32] ?? 0,
                  },
                }
              : {}),
          });
        }
        speaker.update(head, cues, impacts, linkage);
      } else if (kind === MOTOR) speaker.controls(body);
      else if (kind === VOICE) speaker.play(body);
      at += 2 + length;
    }
  }

  // --- What the driver does ---

  const holding = new Map<string, number>();
  let tapped = 0;
  let touchX = 0,
    touchY = 0;
  let focused = false;
  let padBefore = 0;
  let nextPulse = 0;
  let actuator: GamepadHapticActuator | undefined;
  const unsupported = new WeakSet<GamepadHapticActuator>();
  const { signal } = events;
  const on = <K extends keyof HTMLElementEventMap>(
    name: K,
    listener: (event: HTMLElementEventMap[K]) => void,
  ) => canvas.addEventListener(name, listener, { signal });

  function photo(action: PhotoAction) {
    if (disposed || !ready || !running) return;
    if (action !== "toggle") {
      if (action === "hide") canvas.focus({ preventScroll: true });
      camera.act(action);
      return;
    }
    tapped = 0;
    touchX = touchY = 0;
    contacts.clear();
    holding.delete("controller");
    padBefore = -1;
    armed = false;
    touchStick = 0;
    if (camera.active) {
      camera.close();
      returning = true;
      returningA = returningB = true;
      last = performance.now();
      speaker.running = running;
    } else {
      camera.open(head, painter.body);
      speaker.running = false;
    }
    canvas.focus({ preventScroll: true });
  }

  on("pointerdown", (event) => {
    if (event.button !== 0) return;
    if (camera.active) {
      canvas.focus({ preventScroll: true });
      camera.start(event);
      return;
    }
    const rect = canvas.getBoundingClientRect();
    touchX = (event.clientX - rect.left) / Math.max(1, rect.width);
    touchY = (event.clientY - rect.top) / Math.max(1, rect.height);
    // Hold the outer edge beside the washer zone to look at the
    // driver's mirror. Keep this pointer separate from the pedals.
    if (
      focused &&
      panel === 1 &&
      head[28] === 1 &&
      (touchX <= 0.19 || touchX >= 0.81) &&
      touchY > 0.23 &&
      touchY < 0.51
    ) {
      const pointer = event.pointerId;
      canvas.setPointerCapture(pointer);
      contacts.set(pointer, { button: GLANCE, held: true, pointer });
      touchX = touchY = 0;
      tapped |= GLANCE;
    }
    // The top strip above the washer zone toggles the inner frame.
    if (
      focused &&
      panel === 1 &&
      head[28] === 1 &&
      touchY <= 0.17 &&
      touchX > 0.19 &&
      touchX < 0.81
    ) {
      painter.enclosed = !painter.enclosed;
    }
    // Keep the control clear of the HUD, thumb pads and pause screen.
    if (
      focused &&
      panel === 1 &&
      touchX > 0.19 &&
      touchX < 0.81 &&
      touchY > 0.17 &&
      touchY < 0.57
    ) {
      const pointer = event.pointerId;
      canvas.setPointerCapture(pointer);
      contacts.set(pointer, { button: WASH, held: true, pointer });
      tapped |= WASH;
    }
    speaker.wake(guest.module);
    canvas.focus();
  });
  on("pointermove", (event) => {
    if (camera.active) camera.drag(event);
  });
  function lift(event: PointerEvent): void {
    contacts.delete(event.pointerId);
    camera.end(event);
  }
  on("pointerup", lift);
  on("pointercancel", lift);
  on("lostpointercapture", lift);
  on("wheel", (event) => {
    if (!camera.active || event.ctrlKey || event.metaKey) return;
    event.preventDefault();
    camera.wheel(event.deltaY * (event.deltaMode === 0 ? 1 : 16));
  });
  on("keydown", (event) => {
    if (event.code === "KeyP" && !event.ctrlKey && !event.metaKey && !event.altKey) {
      event.preventDefault();
      canvas.blur();
      return;
    }
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    if (event.code === "KeyO" || (camera.active && event.code === "Escape")) {
      event.preventDefault();
      if (!event.repeat) photo("toggle");
      return;
    }
    if (camera.active) {
      if ((event.repeat && holding.has(event.code)) || camera.key(event.code, event.repeat))
        event.preventDefault();
      return;
    }
    if (event.code === "KeyI" && head[28] === 1) {
      event.preventDefault();
      if (!event.repeat) painter.enclosed = !painter.enclosed;
      return;
    }
    const key = KEYS[event.code];
    if (!key || (event.repeat && !holding.has(event.code))) return;
    event.preventDefault();
    speaker.wake(guest.module);
    if (!event.repeat) tapped |= key;
    holding.set(event.code, key);
  });
  on("keyup", (event) => {
    camera.up(event.code);
    holding.delete(event.code);
  });
  on("focus", () => {
    focused = true;
  });
  // Let keyboard users tab through photo controls without leaving
  // the current exposure. Tabbing past the toolbar pauses as usual.
  const tool = (target: EventTarget | null) =>
    camera.active && target instanceof Element && target.closest(".photo-controls");
  const release = () => {
    focused = false;
    camera.release();
    holding.clear();
    contacts.clear();
    tapped = 0;
    touchX = touchY = 0;
    if (running) onRest?.((resting = true));
  };
  on("blur", (event) => {
    camera.release();
    // A key released over the toolbar no longer reaches the canvas.
    holding.clear();
    if (!tool(event.relatedTarget)) release();
  });
  canvas.parentElement?.addEventListener(
    "focusout",
    (event) => {
      if (tool(event.target) && event.relatedTarget !== canvas && !tool(event.relatedTarget))
        release();
    },
    { signal },
  );
  // A tab switch may suspend animation frames before the next tick.
  const loseFocus = () => {
    canvas.blur();
    if (focused) release();
  };
  window.addEventListener("blur", loseFocus, { signal });
  document.addEventListener(
    "visibilitychange",
    () => {
      if (document.hidden) loseFocus();
    },
    { signal },
  );
  canvas.addEventListener(
    "pad",
    (event) => {
      if (camera.active) return;
      const contact = (event as CustomEvent<PadSignal>).detail;
      const { button, held, pointer, axis } = contact;
      if (!held) {
        contacts.delete(pointer);
      } else if (axis !== undefined) {
        // Captured pointer motion must not repeat a tap, resume a
        // paused race or revive a contact released on a menu change.
        if (contacts.has(pointer)) {
          tapped &= ~button;
          contacts.set(pointer, contact);
        }
      } else {
        speaker.wake(guest.module);
        tapped |= button;
        if (panel === 1 && (button < 32 || button === CLUTCH)) contacts.set(pointer, contact);
      }
    },
    { signal },
  );

  /** A game controller, if one is plugged in: the stick steers, the triggers drive. */
  function controller(pad?: Gamepad): { steer: number; gas: number; brake: number } {
    actuator = pad?.vibrationActuator;
    if (actuator && unsupported.has(actuator)) actuator = undefined;
    if (!pad || !focused) {
      holding.delete("controller");
      padBefore = 0;
      return { steer: 0, gas: 0, brake: 0 };
    }
    const stick = pad.axes[0] ?? 0;
    const steady = Math.abs(stick) < 0.09 ? 0 : stick;
    const pressed = (index: number) => pad.buttons[index]?.pressed ?? false;
    let bits = 0;
    // Save and Back share the handbrake's face buttons. Wait for
    // either button held across a resume to be lifted.
    returningA &&= pressed(0);
    returningB &&= pressed(1);
    if (pressed(0) && !returningA) bits |= 16;
    if (pressed(1) && !returningB)
      bits |= panel === 0 ? SCHOOL : panel >= 6 && panel <= 10 ? 1024 : 16;
    if (pressed(3)) bits |= 32;
    // A replay still uses both D-pad directions to jump.
    if (pressed(2)) bits |= ghost !== undefined && (panel === 4 || panel === 11) ? CLASS : MANUAL;
    if (pressed(10)) bits |= 2048;
    if (pressed(11)) bits |= ASSISTS;
    if (pressed(4)) bits |= LOWER;
    if (pressed(5)) bits |= RAISE;
    if (pressed(9) || pressed(7)) bits |= 64;
    if (pressed(14)) bits |= 1;
    if (pressed(15)) bits |= ghost !== undefined && panel === 1 ? CLASS : 2;
    if (pressed(13)) bits |= 1024;
    if (pressed(8)) bits |= panel === 0 ? CLASS : 128;
    if (pressed(12)) bits |= panel === 0 ? EVENT : panel >= 6 && panel <= 8 ? CLASS : 512;
    tapped |= bits & ~padBefore;
    padBefore = bits;
    const across = pad.axes[2] ?? 0;
    if (across < 0.44) rightFlick = false;
    if (across > 0.76 && !rightFlick) {
      rightFlick = true;
      if (!camera.active && head[28] === 1 && Math.abs(pad.axes[3] ?? 0) < 0.5)
        painter.enclosed = !painter.enclosed;
    }
    const wash = panel === 1 && across < -0.76 && Math.abs(pad.axes[3] ?? 0) < 0.5;
    // Clicking the left stick still starts and exits replays on the
    // other screens. During a live stage, holding it checks the mirror.
    const glance = panel === 1 && head[28] === 1 && pressed(10);
    const continuous = (bits & 16) | (wash ? WASH : 0) | (glance ? GLANCE : 0);
    if (continuous) holding.set("controller", continuous);
    else holding.delete("controller");
    return {
      steer: -Math.sign(steady) * Math.abs(steady) ** 1.6,
      gas: pad.buttons[7]?.value ?? 0,
      brake: pad.buttons[6]?.value ?? 0,
    };
  }

  // --- Frames ---

  let resting = true;
  let last = 0;
  // The picture is drawn smaller than the screen when the card cannot keep up.
  let detail = 1;
  let slow = 0;
  let quick = 0;
  // What drawing smaller has to beat. Some screens show thirty frames however little there is to draw.
  let usual = 0;
  let first: { detail: number; usual: number } | undefined;
  let capped = false;

  function layout(): number {
    const box = canvas.getBoundingClientRect();
    if (box.width < 1 || box.height < 1) return 0;
    const fair = Math.sqrt(3_700_000 / (box.width * box.height));
    const ratio = Math.min(window.devicePixelRatio || 1, fair);
    const width = Math.round(box.width * ratio);
    const height = Math.round(box.height * ratio);
    if (width !== canvas.width || height !== canvas.height) {
      canvas.width = width;
      canvas.height = height;
    }
    // The cockpit and HUD always use the full canvas. Limit the
    // offscreen buffers independently for software and small devices.
    const cap = painter.economy ? Math.sqrt(400_000 / (width * height)) : 1;
    const scale = Math.min(cap, camera.active ? 1 : detail);
    painter.resize(Math.max(1, Math.round(width * scale)), Math.max(1, Math.round(height * scale)));
    return ratio;
  }

  /** Follows the time between frames and picks a size the card can draw in time. */
  function pace(milliseconds: number): void {
    slow = milliseconds > 21 ? slow + 1 : Math.max(0, slow - 0.5);
    quick = milliseconds < 17.5 ? quick + 1 : 0;
    usual += (Math.min(milliseconds, 200) - usual) * 0.05;
    if (slow > 40 && !capped) {
      first ??= { detail, usual };
      if (detail <= 0.45) {
        // As small as it gets. If that did not help, the wait is not for the card.
        if (usual > first.usual * 0.9) detail = first.detail;
        capped = true;
        return;
      }
      detail = Math.max(0.45, detail * 0.86);
      slow = 0;
      quick = -600;
    } else if (quick > 240 && detail < 1) {
      detail = Math.min(1, detail * 1.1);
      first = undefined;
      quick = 0;
    }
  }

  function step(seconds: number): void {
    const device = focused
      ? (navigator.getGamepads?.().find((one) => one?.mapping === "standard") ?? undefined)
      : undefined;
    if (device && !camera.active) {
      const tilt = device.axes[3] ?? 0;
      if (Math.abs(tilt) < 0.2) armed = true;
      touchStick = tilt < -0.88 && armed ? touchStick + Math.min(seconds, 0.08) : 0;
      if (touchStick > 0.28) photo("toggle");
    }
    if (camera.active && camera.move(seconds, device)) {
      photo("toggle");
      return;
    }
    const pixelRatio = layout();
    if (!pixelRatio) return;
    if (camera.active) {
      const exposure = camera.prepare(pixelRatio, painter.economy, (input) => {
        guest.step(input, take);
        return head;
      });
      if (exposure) {
        painter.paint(head, canvas.width, canvas.height, exposure);
        head[2] = 0;
        camera.exposed();
      }
      return;
    }
    const pad = controller(device);
    // Down on the right stick is a separate, progressive pedal.
    // Re-centre after leaving the photo controls before taking it up.
    const clutch = armed ? Math.min(1, Math.max(0, ((device?.axes[3] ?? 0) - 0.2) / 0.72)) : 0;
    let gas = pad.gas,
      brake = pad.brake,
      thumb = 0;
    let held = tapped;
    for (const key of holding.values()) held |= key;
    for (const { button, axis } of contacts.values()) {
      if (axis === undefined) held |= button;
      else if (button <= 2) thumb += axis;
      else {
        // Brake is left of Gas. A thumb can coast in the gap.
        brake = Math.max(brake, axis);
        gas = Math.max(gas, -axis);
      }
    }
    const input = new Float32Array([
      seconds,
      // Preserve simultaneous steering taps when an event key uses
      // more bits than a float can represent as an exact integer.
      held & 0x00ff_ffff,
      tapped & 0x00ff_ffff,
      canvas.width,
      canvas.height,
      speaker.wanted,
      pad.steer,
      gas,
      brake,
      painter.economy ? 1 : 0,
      touchX * canvas.width,
      touchY * canvas.height,
      speaker.clocked ? 1 : 0,
      thumb,
      pixelRatio,
      (tapped & EVENT) >>> 24,
      // Words 16 through 22 are reserved for a photo exposure.
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      held & CLUTCH ? 1 : clutch,
      (held & (WASH | GLANCE)) >>> 24,
    ]);
    touchX = touchY = 0;
    tapped = 0;
    guest.step(input, take);
    // Discard the photographic accumulation when play resumes.
    if (returning) {
      head[2] = 1;
      returning = false;
    }
    painter.paint(head, canvas.width, canvas.height);
    // Short pulses expire on their own if the tab loses focus or play stops.
    const impact = head[32] ?? 0;
    const slip = head[33] ?? 0;
    const now = performance.now();
    if (focused && actuator?.playEffect && now >= nextPulse && impact + slip > 0.05) {
      nextPulse = now + 42;
      const motor = actuator;
      void motor
        .playEffect("dual-rumble", {
          duration: 60,
          strongMagnitude: impact,
          weakMagnitude: slip,
        })
        .catch(() => {
          unsupported.add(motor);
        });
    }
  }

  function tick(now: number): void {
    if (!running) return;
    const passed = now - last;
    last = now;
    try {
      if (!camera.active && !returning) pace(passed);
      step(returning ? 1 / 60 : passed / 1000);
    } catch (error) {
      close();
      onFail?.();
      throw error;
    }
    if (focused === resting) onRest?.((resting = !focused));
    frame = requestAnimationFrame(tick);
  }

  // The valley is built a piece at a time, so that the page can still scroll.
  const nothing = new Float32Array(9);
  // The sun hangs where drive/land.sq puts it.
  const sun = unitLong([0.5497, 0.247, 0.798]);
  const built = new Promise<void>((done, fail) => {
    const build = () => {
      try {
        if (disposed) return done();
        if (!ready) guest.step(nothing, take);
        else if (painter.prepare(sun, onProgress)) return done();
        requestAnimationFrame(build);
      } catch (error) {
        fail(error);
      }
      return undefined;
    };
    build();
  });
  try {
    await built;
    if (!disposed) {
      step(0.016);
      onProgress?.(1);
    }
  } catch (error) {
    close();
    throw error;
  }
  canvas.addEventListener(
    "webglcontextlost",
    () => {
      close();
      onFail?.();
    },
    { signal },
  );

  return {
    photo,
    play() {
      if (disposed) return;
      speaker.wake(guest.module);
      canvas.focus({ preventScroll: true });
      // The service park is interactive. Focus and resume without joining a grid.
    },
    setRunning(next) {
      if (running === next || disposed) return;
      running = next;
      speaker.running = next && !camera.active;
      if (running) {
        last = performance.now();
        frame = requestAnimationFrame(tick);
      } else cancelAnimationFrame(frame);
    },
    setMuted(muted) {
      speaker.muted = muted;
    },
    dispose: close,
  };
};
