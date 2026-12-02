import { BackSide, Color, MeshBasicMaterial, ShaderMaterial, Vector3 } from "three";

const PAPER = new Color("#fdf9f4");
const INK = new Color("#040304");

/** Uniforms every squid material shares, so one write updates them all. */
export const uniforms = {
  uPaper: { value: PAPER },
  uInk: { value: INK },
  // Light direction in view space: it stays put while the squid turns under it.
  uLight: { value: new Vector3(-0.5, 0.62, 0.6).normalize() },
  // Halftone cell size in device pixels.
  uCell: { value: 6 },
  // Outline width as a fraction of view depth, so it stays the same width on screen.
  uOutline: { value: 0.002 },
};

/**
 * Paper with a halftone shadow. The lit side is flat paper; the shadow side is
 * printed as ink dots on a screen-space grid, the way a one-colour press shades.
 */
export const paperMaterial = new ShaderMaterial({
  uniforms,
  vertexShader: /* glsl */ `
    varying vec3 vNormal;
    void main() {
      vNormal = normalize(normalMatrix * normal);
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    }
  `,
  fragmentShader: /* glsl */ `
    uniform vec3 uPaper;
    uniform vec3 uInk;
    uniform vec3 uLight;
    uniform float uCell;
    varying vec3 vNormal;

    void main() {
      float lit = dot(normalize(vNormal), uLight);
      float shade = 1.0 - smoothstep(-0.35, 0.42, lit);

      // A 45 degree dot screen.
      vec2 cell = gl_FragCoord.xy / uCell;
      cell = vec2(cell.x + cell.y, cell.x - cell.y) * 0.7071;
      float distance = length(fract(cell) - 0.5);

      float radius = 0.47 * sqrt(shade);
      float edge = 0.9 / uCell;
      float dotInk = (1.0 - smoothstep(radius - edge, radius + edge, distance)) * step(0.015, shade);

      gl_FragColor = vec4(mix(uPaper, uInk, dotInk), 1.0);
      #include <colorspace_fragment>
    }
  `,
});

/** An inverted hull: the mesh again, pushed out along its normals and drawn inside-out in ink. */
export const outlineMaterial = new ShaderMaterial({
  uniforms,
  side: BackSide,
  vertexShader: /* glsl */ `
    uniform float uOutline;
    void main() {
      vec4 view = modelViewMatrix * vec4(position, 1.0);
      view.xyz += normalize(normalMatrix * normal) * uOutline * -view.z;
      gl_Position = projectionMatrix * view;
    }
  `,
  fragmentShader: /* glsl */ `
    uniform vec3 uInk;
    void main() {
      gl_FragColor = vec4(uInk, 1.0);
      #include <colorspace_fragment>
    }
  `,
});

export const inkMaterial = new MeshBasicMaterial({ color: INK });
export const glintMaterial = new MeshBasicMaterial({ color: PAPER });
