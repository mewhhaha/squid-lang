import type { V3 } from "./view";

export type Exposure = {
  // Focus is measured along the optical axis, in metres.
  distance: number;
  stop: number;
  ev: number;
};

// Paired squares on the unit pupil and inside a pixel. Each row gives
// the squared radius fraction, two starting angles and the relative
// rotation of the pupil. Spread the angles out so the points cover the
// blur disc both in front of and behind the subject.
const SQUARES = [
  [0.49715233, 0.49581691, 1.27437361, 3.93045253],
  [0.14282802, 0.90171317, 0.87910767, 5.28770528],
  [0.22227304, 0.22594612, 1.47566163, 2.39506052],
  [0.27589283, 1.07592203, 0.65864922, 5.88357632],
  [0.08014154, 0.63111214, 0.15619579, 2.50842006],
  [0.49992451, 0.10864576, 0.9376401, 0.58097817],
  [0.25308719, 1.5266851, 1.23563421, 1.32605438],
  [0.0424904, 0.84729834, 0.65908245, 4.22685891],
] as const;

/** A thin lens with a 24 mm vertical gate. All rays at this pixel
 * intersect at the same point in the focused plane. */
export function through(
  sample: number,
  settings: Exposure,
  eye: V3,
  right: V3,
  up: V3,
  wide: number,
  high: number,
  width: number,
  height: number,
): { eye: V3; shift: [number, number] } {
  if (sample === 0) return { eye, shift: [0, 0] };
  const n = sample - 1;
  const [radius, first, second, relative] = SQUARES[Math.floor(n / 8)]!;
  // The centre ray in the first group needs its share of the variance.
  const scale = n < 8 ? 9 / 8 : 1;
  const other = (n & 4) !== 0;
  const r = other ? 1 - radius : radius;
  // Visit opposite corners in succession. A quarter turn cancels any
  // preference for vertical or horizontal edges. Swapping the two radii
  // and reversing the lens angle cancels pixel/pupil correlation.
  const angle = (other ? second : first) + Math.PI * ((n & 1) + (n & 2) / 4);
  const jitter = Math.sqrt((scale * (1 - r)) / 3);
  const pupil = (0.012 / high / (2 * settings.stop)) * Math.sqrt(scale * r) * (other ? -1 : 1);
  const x = pupil * Math.cos(angle + relative);
  const y = pupil * Math.sin(angle + relative);
  return {
    eye: [
      eye[0] + right[0] * x + up[0] * y,
      eye[1] + right[1] * x + up[1] * y,
      eye[2] + right[2] * x + up[2] * y,
    ],
    shift: [
      (2 * jitter * Math.cos(angle)) / width - x / (wide * settings.distance),
      (2 * jitter * Math.sin(angle)) / height - y / (high * settings.distance),
    ],
  };
}
