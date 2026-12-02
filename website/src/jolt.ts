import { GAME_BUILD_MS } from "./site";

const SVG = "http://www.w3.org/2000/svg";
/** The shake lasts as long as a full build of the game the site talks about, so a visitor can feel that time. */
const DURATION = GAME_BUILD_MS;
/** How far the page is thrown, and how far its red and blue are pulled apart, in pixels at the first jolt. */
const THROW = 13;
const SPLIT = 13;
/** Room the filter keeps around the page, in pixels: more than a jolt can move it. Matches the margin in the stylesheet. */
const MARGIN = 48;
/** Milliseconds between jolts. Slow enough that it reads as a shake, not a flicker. */
const BEAT = 46;

/** One matrix per colour channel: each keeps that channel and the alpha, and drops the rest. */
const CHANNELS = [
  "1 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0",
  "0 0 0 0 0  0 1 0 0 0  0 0 0 0 0  0 0 0 1 0",
  "0 0 0 0 0  0 0 0 0 0  0 0 1 0 0  0 0 0 1 0",
];

let filter: SVGFilterElement | undefined;
let offsets: SVGFEOffsetElement[] = [];
let frame = 0;

/**
 * Builds the filter once: the page split into red, green and blue, each slid
 * by its own offset, then laid back over one another. Sliding all three moves
 * the page; sliding them by different amounts pulls its colours apart.
 */
function build(): SVGFilterElement {
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("width", "0");
  svg.setAttribute("height", "0");
  svg.setAttribute("aria-hidden", "true");
  svg.style.position = "absolute";

  const made = document.createElementNS(SVG, "filter");
  made.id = "jolt";
  made.setAttribute("filterUnits", "userSpaceOnUse");
  made.setAttribute("x", String(-MARGIN));
  made.setAttribute("y", String(-MARGIN));
  made.setAttribute("color-interpolation-filters", "sRGB");

  offsets = CHANNELS.map((values, channel) => {
    const pick = document.createElementNS(SVG, "feColorMatrix");
    pick.setAttribute("in", "SourceGraphic");
    pick.setAttribute("type", "matrix");
    pick.setAttribute("values", values);
    const offset = document.createElementNS(SVG, "feOffset");
    offset.setAttribute("result", `channel${channel}`);
    made.append(pick, offset);
    return offset;
  });

  // Each layer holds one channel, so screening them together adds them back up.
  const pair = document.createElementNS(SVG, "feBlend");
  pair.setAttribute("mode", "screen");
  pair.setAttribute("in", "channel0");
  pair.setAttribute("in2", "channel1");
  pair.setAttribute("result", "pair");
  const all = document.createElementNS(SVG, "feBlend");
  all.setAttribute("mode", "screen");
  all.setAttribute("in", "pair");
  all.setAttribute("in2", "channel2");
  made.append(pair, all);

  svg.append(made);
  document.body.append(svg);
  return made;
}

/**
 * Shakes the whole page and pulls its colours apart for a moment, as if the
 * squid had hit the glass. Does nothing, and says so, for a visitor who asked
 * for less motion.
 */
export function jolt(): boolean {
  if (!window.matchMedia("(prefers-reduced-motion: no-preference)").matches) return false;
  const page = document.getElementById("app");
  if (!page) return false;

  filter ??= build();
  const [red, green, blue] = offsets;
  if (!red || !green || !blue) return false;

  // The filter works on the page and the margin of water painted round it, so
  // a channel that slides sideways brings water in with it, not an empty strip.
  filter.setAttribute("width", String(page.offsetWidth + 2 * MARGIN));
  filter.setAttribute("height", String(page.offsetHeight + 2 * MARGIN));

  cancelAnimationFrame(frame);
  page.style.filter = "url(#jolt)";

  const start = performance.now();
  let beat = -1;
  let throwX = 0;
  let throwY = 0;
  let pull = 1;

  const tick = (now: number) => {
    const elapsed = now - start;
    if (elapsed >= DURATION) {
      page.style.filter = "";
      return;
    }
    frame = requestAnimationFrame(tick);

    // A new direction on every beat, each weaker than the last.
    const at = Math.floor(elapsed / BEAT);
    if (at !== beat) {
      beat = at;
      const fade = (1 - elapsed / DURATION) ** 1.6;
      const angle = Math.random() * Math.PI * 2;
      throwX = Math.cos(angle) * THROW * fade;
      throwY = Math.sin(angle) * THROW * 0.6 * fade;
      // The colours part sideways, and swap sides from beat to beat.
      pull = (at % 2 ? -1 : 1) * SPLIT * fade * (0.6 + 0.4 * Math.random());

      const y = throwY.toFixed(1);
      red.setAttribute("dx", (throwX - pull).toFixed(1));
      red.setAttribute("dy", y);
      green.setAttribute("dx", throwX.toFixed(1));
      green.setAttribute("dy", y);
      blue.setAttribute("dx", (throwX + pull).toFixed(1));
      blue.setAttribute("dy", y);
    }
  };
  frame = requestAnimationFrame(tick);
  return true;
}
