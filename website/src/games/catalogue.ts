import build from "./build.json";
import blocks from "./wasm/blocks.wasm?url";
import bunker from "./wasm/bunker.wasm?url";
import drive from "./wasm/drive.wasm?url";
import flyer from "./wasm/flyer.wasm?url";
import snack from "./wasm/snack.wasm?url";
import squidlings from "./wasm/squidlings.wasm?url";
import tide from "./wasm/tide.wasm?url";
import blocksPoster from "./posters/blocks.webp";
import bunkerPoster from "./posters/bunker.png";
import drivePoster from "./posters/drive.webp";
import flyerPoster from "./posters/flyer.png";
import snackPoster from "./posters/snack.png";
import squidlingsPoster from "./posters/squidlings.png";
import tidePoster from "./posters/tide.png";
import blocksPreview from "./previews/blocks.mp4";
import bunkerPreview from "./previews/bunker.mp4";
import drivePreview from "./previews/drive.mp4";
import flyerPreview from "./previews/flyer.mp4";
import snackPreview from "./previews/snack.mp4";
import squidlingsPreview from "./previews/squidlings.mp4";
import tidePreview from "./previews/tide.mp4";

export type GameId = keyof typeof build.games;

/** A button for thumbs, and the bits it holds down. */
export type PadButton = { label: string; name: string; button: number };

export type GameInfo = {
  id: GameId;
  name: string;
  /** The game it takes after. */
  after: string;
  pitch: string;
  /** What the picture shows, for people who cannot see it. */
  alt: string;
  url: string;
  poster: string;
  preview: string;
  /** A screen of pixels, a land of blocks, or a road lit like a photograph. The last two need WebGL. */
  kind: "screen" | "land" | "road";
  /** Where to start reading, from the root of the repository. */
  source: string;
  keys: Array<[keys: string, action: string]>;
  move: PadButton[];
  act: PadButton[];
};

const arrows = (up: number, left: number, down: number, right: number): PadButton[] => [
  { label: "↑", name: "Up", button: up },
  { label: "←", name: "Left", button: left },
  { label: "↓", name: "Down", button: down },
  { label: "→", name: "Right", button: right },
];

const pad = arrows(4, 1, 8, 2);
const fire = (label: string): PadButton => ({ label, name: label, button: 16 });
const alt = (label: string): PadButton => ({ label, name: label, button: 32 });

export const games: GameInfo[] = [
  {
    id: "blocks",
    name: "Inkblocks",
    after: "Minecraft, 2009",
    pitch:
      "Punch a tree, craft a pickaxe, dig for iron, light a furnace and be indoors by dark. Nearly four thousand blocks across, with caves, biomes, farm animals and two things you do not want to meet at night. Your world is kept in this browser.",
    alt: "A world made of blocks: hills, trees and water, seen through the eyes of somebody holding out a hand.",
    url: blocks,
    poster: blocksPoster,
    preview: blocksPreview,
    kind: "land",
    source: "website/src/games/blocks",
    keys: [
      ["WASD", "walk"],
      ["Mouse", "look, dig, place"],
      ["Space", "jump, twice to fly in creative"],
      ["E", "pockets and crafting"],
      ["1 to 9", "pick a slot"],
      ["Shift", "sneak"],
      ["R", "run"],
      ["Q", "drop one"],
      ["Finger", "look, pick a slot, rest on a stack to take half"],
      ["G", "survival or creative"],
    ],
    move: arrows(1, 4, 2, 8),
    act: [
      { label: "Dig", name: "Dig", button: 1 << 24 },
      { label: "Place", name: "Place or use", button: 2 << 24 },
      { label: "Jump", name: "Jump", button: 16 },
      { label: "Bag", name: "Pockets", button: 128 },
      { label: "Run", name: "Run", button: 64 },
      { label: "Drop", name: "Drop one", button: 256 },
    ],
  },
  {
    id: "drive",
    name: "Apex Ink",
    after: "1980s mountain rallying",
    pitch:
      "Pick the 1985 Sprinter Trueno, a Trabant or one of four other classics. In Drift Cup, tap the handbrake as you turn, steer into the slide and straighten up to cut your time. Race two wet laps, take on a single rival or chase your best time down North Pass. Switch to Factory to race the original engines and gearing.",
    alt: "Gloved hands on the Trueno’s wheel, a glowing digital speedometer and rivals on a rain-soaked forest road.",
    url: drive,
    poster: drivePoster,
    preview: drivePreview,
    kind: "road",
    source: "website/src/games/drive",
    keys: [
      ["← → or 1–6", "choose a car"],
      ["F in the garage", "practise a drift, a transition or the hairpin from a rolling start"],
      ["B on a lesson card", "choose Open, Footwork, Tandem or Clipping"],
      ["V in Drift School", "watch a gold run. Space changes speed and Enter starts your attempt"],
      [
        "X in the garage",
        "choose two laps, a 1.30 km duel against the Trueno or BMW, or a solo 1 km descent",
      ],
      ["B in the garage", "switch between Drift Cup and Factory"],
      ["B on a descent", "show or hide the ghost of your best run in this car and class"],
      [
        "O or Photo",
        "freeze a run or replay. Drag to orbit, click to focus and press Enter to save a PNG",
      ],
      [
        "← → in replay",
        "jump between passes, drift entries and lap endings, or tap a green flag to review a drift",
      ],
      ["Arrows or WASD", "steer, throttle and brake"],
      [
        "Touch",
        "tap or slide between arrows to steer. Slide between Brake and Gas to adjust the pedals",
      ],
      ["Enter or Space", "start the race"],
      ["Space", "handbrake"],
      ["Shift or Z", "hold the clutch in. Keep on the gas and release for a clutch kick"],
      ["Q / E", "take control and shift down / up"],
      ["M", "switch between manual and automatic shifts"],
      ["T", "toggle steering, throttle and brake assists"],
      ["C", "switch cameras or check all six times at the finish"],
      ["I", "show or hide the windscreen frame in the cockpit"],
      ["G", "end the race and return to the garage"],
      ["V", "watch a demo in the garage, replay your finish or leave the replay"],
      ["H", "show or hide the race display"],
      ["J or tap the windscreen", "wash the glass. Hold for a longer spray"],
      ["N", "toggle the co-driver’s intercom"],
      ["P", "pause"],
      ["R", "recover the car, retry an exercise or restart the replay"],
      [
        "Game controller",
        "left stick to steer, triggers for pedals, right stick down for clutch or left for washer, bumpers to shift, X for gearbox, Back for class and B for Drift School in the garage, right stick click for assists and left stick click for replay",
      ],
    ],
    move: [
      { label: "←", name: "Left", button: 1 },
      { label: "→", name: "Right", button: 2 },
    ],
    act: [
      { label: "Gas", name: "Throttle", button: 4 },
      { label: "Brake", name: "Brake", button: 8 },
      { label: "Clutch", name: "Clutch", button: 33554432 },
      { label: "Slide", name: "Handbrake", button: 16 },
      { label: "View", name: "Change camera", button: 32 },
      { label: "Reset", name: "Back on the road", button: 128 },
      { label: "Nav", name: "Toggle co-driver", button: 512 },
      { label: "Cars", name: "End race and return to garage", button: 1024 },
    ],
  },
  {
    id: "bunker",
    name: "Brine Bunker",
    after: "Wolfenstein 3D, 1992",
    pitch:
      "Crabs hold an undersea bunker. You have an ink pump. Three floors, gold doors and an admiral with a very large hat.",
    alt: "A stone corridor in a first-person shooter. A crab scuttles closer and a squid's face looks out from the bar at the bottom.",
    url: bunker,
    poster: bunkerPoster,
    preview: bunkerPreview,
    kind: "screen",
    source: "website/src/games/bunker",
    keys: [
      ["Arrows or WASD", "walk and turn"],
      ["Space or click", "fire"],
      ["Shift", "sidestep"],
    ],
    move: pad,
    act: [fire("Fire"), alt("Sidestep")],
  },
  {
    id: "flyer",
    name: "Low Flyer",
    after: "Comanche, 1992",
    pitch:
      "Skim the valleys and clear twelve drones out of the sky in two minutes. The hills are a height map, painted one column of the screen at a time.",
    alt: "Green valleys and snowy peaks from a helicopter, with a radar, a hull gauge and a drone in the sights.",
    url: flyer,
    poster: flyerPoster,
    preview: flyerPreview,
    kind: "screen",
    source: "website/src/games/flyer.sq",
    keys: [
      ["Arrows or WASD", "bank, climb and dive"],
      ["Space or click", "fire"],
      ["Shift", "full throttle"],
    ],
    move: pad,
    act: [fire("Fire"), alt("Throttle")],
  },
  {
    id: "tide",
    name: "Low Tide",
    after: "Scorched Earth, 1991",
    pitch:
      "Four crabs, one beach and a disagreement. Mind the wind, watch the sand fall into the holes, and save the whale for somebody special.",
    alt: "Four crabs with cannons on a striped sand dune at sunset. A shot arcs across the sky.",
    url: tide,
    poster: tidePoster,
    preview: tidePreview,
    kind: "screen",
    source: "website/src/games/tide.sq",
    keys: [
      ["Left and right", "aim"],
      ["Up and down", "power"],
      ["Space", "throw"],
      ["Shift", "next weapon"],
    ],
    move: pad,
    act: [fire("Throw"), alt("Weapon")],
  },
  {
    id: "squidlings",
    name: "Save the Squidlings",
    after: "Lemmings, 1991",
    pitch:
      "Twelve small squid walk straight ahead, whatever is in front of them. Pick a digger, build a bridge and get them home across four levels.",
    alt: "A row of small pink squid walks over a bridge one of them is still building, towards a glowing shell.",
    url: squidlings,
    poster: squidlingsPoster,
    preview: squidlingsPreview,
    kind: "screen",
    source: "website/src/games/squidlings.sq",
    keys: [
      ["Mouse", "point at a squid and click"],
      ["Arrows and space", "the same without a mouse"],
      ["Shift", "next job"],
      ["Enter", "start the level again"],
    ],
    move: pad,
    act: [
      fire("Give job"),
      alt("Next job"),
      { label: "Restart", name: "Start the level again", button: 64 },
    ],
  },
  {
    id: "snack",
    name: "Cold Snack",
    after: "SkiFree, 1991",
    pitch:
      "Ski. Jump off the rainbows, spin if you dare, go between the flags. After 900 metres something comes out of the snow, and it only gets faster.",
    alt: "A pink squid on skis weaves between fir trees while a purple monster with tentacles comes down the slope after it.",
    url: snack,
    poster: snackPoster,
    preview: snackPreview,
    kind: "screen",
    source: "website/src/games/snack.sq",
    keys: [
      ["Left and right", "steer, or spin in the air"],
      ["Down", "tuck and go faster"],
      ["Up", "brake"],
      ["Space", "hop"],
    ],
    move: pad,
    act: [fire("Hop")],
  },
];

export const numbers = build;

export const totals = {
  lines: build.lines,
  bytes: Object.values(build.games).reduce((sum, game) => sum + game.bytes, 0),
};
