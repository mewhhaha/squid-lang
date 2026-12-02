import { BackSide, Color, MeshBasicMaterial, NoBlending, ShaderMaterial } from "three";

const INK = new Color("#040304");

/** Uniforms the squid's materials share, so one write updates them all. */
export const uniforms = {
  uInk: { value: INK },
  // How far the bulk is pushed out, as a fraction of view depth, so it is the same width on screen at any size.
  uBulk: { value: 0.002 },
};

/** The squid is one flat colour, like its logo: a silhouette that only turning shows to be a solid. */
export const inkMaterial = new MeshBasicMaterial({ color: INK });

/**
 * Bulk: the mesh again, pushed out along its normals and drawn inside-out in
 * the same ink. It fattens every part by a fixed width on screen, which gives
 * the thin arms the logo's heft however small the squid is drawn.
 */
export const bulkMaterial = new ShaderMaterial({
  uniforms,
  side: BackSide,
  vertexShader: /* glsl */ `
    uniform float uBulk;
    void main() {
      vec4 view = modelViewMatrix * vec4(position, 1.0);
      view.xyz += normalize(normalMatrix * normal) * uBulk * -view.z;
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

/**
 * The eyes are holes, as they are in the logo. This writes clear pixels over
 * whatever the canvas holds there, so the page shows through them.
 */
export const holeMaterial = new MeshBasicMaterial({
  color: 0x000000,
  opacity: 0,
  transparent: true,
  blending: NoBlending,
});
