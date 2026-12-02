import {
  type BufferGeometry,
  DynamicDrawUsage,
  ExtrudeGeometry,
  Group,
  InstancedMesh,
  LatheGeometry,
  MathUtils,
  Matrix4,
  Mesh,
  PerspectiveCamera,
  Quaternion,
  Scene,
  Shape,
  SphereGeometry,
  SplineCurve,
  TorusGeometry,
  Vector2,
  Vector3,
  WebGLRenderer,
} from "three";
import { mergeVertices } from "three/addons/utils/BufferGeometryUtils.js";
import { Limb } from "./limb";
import { glintMaterial, inkMaterial, outlineMaterial, paperMaterial, uniforms } from "./materials";

export type SquidScene = {
  /** Start or stop the render loop, for when the stage scrolls out of view. */
  setRunning(running: boolean): void;
  setReducedMotion(reduced: boolean): void;
  dispose(): void;
};

const FOV = MathUtils.degToRad(26);
/** Mantle tip to tentacle clubs, and tentacle to tentacle, in scene units. */
const SQUID_HEIGHT = 5.75;
const SQUID_WIDTH = 4.6;
/** The squid's own origin sits at its mantle, so lift it to centre the whole animal. */
const CENTRE_LIFT = 0.57;
/** A squid is a little flatter front to back than it is wide. */
const FLATTEN = 0.86;

const INK_BLOBS = 72;
const TAU = Math.PI * 2;

/** Adds a mesh and its ink outline, which shares the geometry and so follows any animation. */
function inked(parent: Group, geometry: BufferGeometry): Mesh {
  const mesh = new Mesh(geometry, paperMaterial);
  const hull = new Mesh(geometry, outlineMaterial);
  mesh.frustumCulled = false;
  hull.frustumCulled = false;
  mesh.add(hull);
  parent.add(mesh);
  return mesh;
}

// The body follows the drawn mark: a straight tube under a broad arrowhead,
// a collar, and a head that flares into a bell. Heights and radii are in scene
// units, with the collar a little below the origin.

/** Turns a silhouette, listed from the bottom up, into a solid of revolution. */
function turned(silhouette: Array<[radius: number, height: number]>): BufferGeometry {
  const curve = new SplineCurve(silhouette.map(([radius, height]) => new Vector2(radius, height)));
  return new LatheGeometry(curve.getPoints(72), 48);
}

/** The mantle: a straight-sided tube that narrows to a point inside the fins. */
function mantleGeometry(): BufferGeometry {
  return turned([
    // Starts inside the head, so its open end never shows.
    [0.3, -0.66],
    [0.52, -0.52],
    [0.6, -0.3],
    [0.6, 0.3],
    [0.58, 0.68],
    [0.46, 1.1],
    [0.31, 1.5],
    [0.15, 1.86],
    [0.045, 2.07],
    [0, 2.14],
  ]);
}

/** The head: a bell that flares to a rim, closed underneath where the arms leave it. */
function headGeometry(): BufferGeometry {
  return turned([
    [0, -1.64],
    [0.4, -1.63],
    [0.7, -1.57],
    [0.8, -1.45],
    [0.76, -1.3],
    [0.67, -1.1],
    [0.63, -0.85],
    [0.6, -0.6],
    [0.5, -0.44],
    [0.3, -0.36],
  ]);
}

/** One fin: half of the mark's arrowhead, hinged on the body axis. */
function finGeometry(): BufferGeometry {
  const outline = new Shape();
  outline.moveTo(0, 2.138);
  outline.bezierCurveTo(0.094, 2.138, 0.2, 1.879, 0.376, 1.668);
  outline.bezierCurveTo(0.565, 1.432, 0.824, 1.268, 1.035, 1.056);
  outline.bezierCurveTo(1.153, 0.938, 1.141, 0.868, 0.988, 0.809);
  outline.bezierCurveTo(0.859, 0.75, 0.718, 0.715, 0.541, 0.679);
  outline.lineTo(0, 0.6);
  outline.closePath();

  const extruded = new ExtrudeGeometry(outline, {
    depth: 0.05,
    bevelEnabled: true,
    bevelThickness: 0.035,
    bevelSize: 0.035,
    bevelSegments: 4,
    curveSegments: 20,
  });
  extruded.translate(0, 0, -0.025);
  // Weld the extrusion's split edges so the fin shades as one soft pillow and its outline has no gaps.
  extruded.deleteAttribute("normal");
  extruded.deleteAttribute("uv");
  const welded = mergeVertices(extruded, 1e-4);
  welded.computeVertexNormals();
  extruded.dispose();
  return welded;
}

export function createSquidScene(
  canvas: HTMLCanvasElement,
  /** The element the canvas fills. */
  host: HTMLElement,
  /** A box inside the host that the squid should fit, so the stylesheet decides where it floats. */
  berth: HTMLElement,
  options: { reducedMotion: boolean },
): SquidScene {
  const renderer = new WebGLRenderer({ canvas, alpha: true, antialias: true });
  renderer.setClearColor(0x000000, 0);

  const scene = new Scene();
  const camera = new PerspectiveCamera(MathUtils.radToDeg(FOV), 1, 0.1, 100);

  // root: where the squid sits on the stage. spin: how the visitor has turned it.
  // body: its own swimming motion.
  const root = new Group();
  const spin = new Group();
  const body = new Group();
  scene.add(root);
  root.add(spin);
  spin.add(body);

  const disposables: BufferGeometry[] = [];
  const keep = <T extends BufferGeometry>(geometry: T): T => {
    disposables.push(geometry);
    return geometry;
  };

  // Mantle and fins pulse together when the squid breathes.
  const mantle = new Group();
  body.add(mantle);
  inked(mantle, keep(mantleGeometry()));
  const collar = inked(mantle, keep(new TorusGeometry(0.6, 0.1, 14, 56)));
  collar.rotation.x = Math.PI / 2;
  collar.position.y = -0.46;
  const fin = keep(finGeometry());
  const finRight = inked(mantle, fin);
  const finLeft = inked(mantle, fin);
  finLeft.scale.x = -1;

  const head = inked(body, keep(headGeometry()));
  head.scale.z = FLATTEN;

  const eyeGeometry = keep(new SphereGeometry(1, 28, 20));
  const eyes = [-1, 1].map((side) => {
    const eye = new Group();
    // Two tall ovals, close together on the front of the head: the mark's stare.
    eye.position.set(side * 0.27, -1.03, 0.51);
    eye.rotation.y = side * 0.37;
    const pupil = new Mesh(eyeGeometry, inkMaterial);
    pupil.scale.set(0.2, 0.255, 0.07);
    const glint = new Mesh(eyeGeometry, glintMaterial);
    glint.position.set(-0.055, 0.1, 0.055);
    glint.scale.set(0.062, 0.062, 0.03);
    eye.add(pupil, glint);
    body.add(eye);
    return eye;
  });

  // Eight arms in a ring, and the two long feeding tentacles out to the sides.
  // The ring is turned a sixteenth of a step off the tentacles' line, so no arm
  // hides exactly behind another and all eight show as a fan from the front.
  const limbs: Limb[] = [];
  for (let arm = 0; arm < 8; arm++) {
    const angle = ((arm + 0.25) / 8) * TAU;
    const quirk = ((arm * 37) % 5) / 4;
    // Arms that point at the viewer are foreshortened, so they get more length.
    const length = 1 + 0.5 * Math.abs(Math.sin(angle)) + 0.14 * quirk;
    limbs.push(new Limb("arm", angle, length, arm * 0.9, 0.3 * quirk - 0.15));
  }
  limbs.push(new Limb("tentacle", 0, 2.7, 0.6), new Limb("tentacle", Math.PI, 2.7, 2.4));
  for (const limb of limbs) inked(body, keep(limb.geometry));

  // Ink lives in the water, not on the squid: it stays where it was squirted.
  const ink = new InstancedMesh(keep(new SphereGeometry(1, 20, 14)), inkMaterial, INK_BLOBS);
  ink.instanceMatrix.setUsage(DynamicDrawUsage);
  ink.frustumCulled = false;
  const hidden = new Matrix4().makeScale(0, 0, 0);
  for (let blob = 0; blob < INK_BLOBS; blob++) ink.setMatrixAt(blob, hidden);
  scene.add(ink);
  const blobs = Array.from({ length: INK_BLOBS }, () => ({
    position: new Vector3(),
    velocity: new Vector3(),
    size: 0,
    age: 0,
    life: 0,
  }));
  let nextBlob = 0;
  let inkAlive = false;

  // --- state -------------------------------------------------------------

  let reduced = options.reducedMotion;
  let time = 1.7;
  let yaw = -0.12;
  let pitch = 0.04;
  let yawSpeed = 0;
  let pitchSpeed = 0;
  let idle = 10;
  let dragging = false;
  // A squirt kicks the squid along its own axis; a spring brings it back.
  let jet = 0;
  let kick = 0;
  let kickSpeed = 0;
  let blink = 0;
  let nextBlink = 3;
  let dirty = true;

  const scratch = new Matrix4();
  const still = new Quaternion();
  const scaleOf = new Vector3();
  const funnel = new Vector3();
  const down = new Vector3();

  function squirt(): void {
    jet = 1;
    kickSpeed = 3.4;
    body.updateWorldMatrix(true, false);
    funnel.set(0, -1.75, 0.15).applyMatrix4(body.matrixWorld);
    down.set(0, -1, 0).transformDirection(body.matrixWorld);
    for (let puff = 0; puff < 24; puff++) {
      const blob = blobs[nextBlob];
      nextBlob = (nextBlob + 1) % INK_BLOBS;
      if (!blob) continue;
      const push = 1.3 + 2.6 * Math.random();
      blob.position.copy(funnel);
      blob.velocity
        .set(Math.random() - 0.5, Math.random() - 0.5, Math.random() - 0.5)
        .multiplyScalar(2.1)
        .addScaledVector(down, push);
      blob.size = 0.1 + 0.3 * Math.random() ** 2;
      blob.life = 1.9 + 1.7 * Math.random();
      // Negative age staggers the puffs into a short burst.
      blob.age = -puff * 0.014;
    }
    inkAlive = true;
  }

  function stepInk(dt: number): void {
    if (!inkAlive) return;
    inkAlive = false;
    const drag = Math.exp(-1.9 * dt);
    blobs.forEach((blob, index) => {
      let size = 0;
      if (blob.age < blob.life) {
        blob.age += dt;
        inkAlive = true;
        if (blob.age > 0) {
          blob.velocity.multiplyScalar(drag);
          blob.position.addScaledVector(blob.velocity, dt);
          const k = blob.age / blob.life;
          const swell = 1 - (1 - Math.min(1, k / 0.22)) ** 3;
          size = blob.size * swell * (1 - MathUtils.smoothstep(k, 0.5, 1));
        }
      }
      scaleOf.setScalar(size);
      ink.setMatrixAt(index, scratch.compose(blob.position, still, scaleOf));
    });
    ink.instanceMatrix.needsUpdate = true;
  }

  function step(dt: number): void {
    if (!reduced) time += dt;
    idle += dt;

    if (!dragging) {
      yaw += yawSpeed * dt;
      pitch += pitchSpeed * dt;
      const friction = Math.exp(-3.2 * dt);
      yawSpeed *= friction;
      pitchSpeed *= friction;
      // Left alone for a moment, it turns back to look at you.
      if (!reduced && idle > 2.4) {
        const ease = 1 - Math.exp(-1.1 * dt);
        const facing = 0.34 * Math.sin(0.22 * time);
        yaw += Math.atan2(Math.sin(facing - yaw), Math.cos(facing - yaw)) * ease;
        pitch += (0.04 - pitch) * ease;
      }
    }
    pitch = MathUtils.clamp(pitch, -0.5, 0.5);
    spin.rotation.set(pitch, yaw, 0);

    // The kick spring and the squirt's decay.
    kickSpeed += (-16 * kick - 4.6 * kickSpeed) * dt;
    kick += kickSpeed * dt;
    jet *= Math.exp(-2.6 * dt);

    const phase = time * 1.25;
    const breath = Math.sin(phase + 0.55 * Math.sin(phase));
    body.position.y = 0.09 * Math.sin(0.9 * time) + kick;
    body.rotation.z = 0.06 + 0.035 * Math.sin(0.6 * time);
    body.rotation.x = 0.06 * Math.sin(0.45 * time + 1);

    const girth = 1 + 0.035 * breath - 0.1 * jet;
    mantle.scale.set(girth, 1 - 0.014 * breath + 0.03 * jet, girth * FLATTEN);
    finRight.rotation.y = 0.2 * Math.sin(1.4 * time) - 0.45 * jet;
    finLeft.rotation.y = -0.2 * Math.sin(1.4 * time + 0.5) + 0.45 * jet;

    const pose = { time, open: 0.2 * Math.sin(phase - 0.9) - 0.6 * jet };
    for (const limb of limbs) limb.update(pose);

    if (!reduced) {
      nextBlink -= dt;
      if (nextBlink < 0) {
        blink = 1;
        nextBlink = 3.5 + 4 * Math.random();
      }
    }
    blink = Math.max(0, blink - dt / 0.16);
    const lid = 1 - 0.92 * Math.sin(Math.PI * blink);
    for (const eye of eyes) eye.scale.y = lid;

    stepInk(dt);
  }

  /** Under reduced motion nothing moves by itself, so only draw while something is changing. */
  function settled(): boolean {
    return (
      !dragging &&
      !inkAlive &&
      jet < 0.01 &&
      Math.abs(kick) < 0.002 &&
      Math.abs(kickSpeed) < 0.01 &&
      Math.abs(yawSpeed) < 0.01 &&
      Math.abs(pitchSpeed) < 0.01 &&
      blink === 0
    );
  }

  // --- layout ------------------------------------------------------------

  function layout(): void {
    const stage = host.getBoundingClientRect();
    const box = berth.getBoundingClientRect();
    const { width, height } = stage;
    if (!width || !height || !box.width || !box.height) return;

    const ratio = Math.min(window.devicePixelRatio, 2);
    renderer.setPixelRatio(ratio);
    renderer.setSize(width, height, false);
    camera.aspect = width / height;

    // Pull the camera back until the squid fits its berth, then slide the squid to the berth's centre.
    const pixelsPerUnit = Math.min(box.height / SQUID_HEIGHT, box.width / SQUID_WIDTH);
    const viewHeight = height / pixelsPerUnit;
    const half = Math.tan(FOV / 2);
    camera.position.z = viewHeight / (2 * half);
    camera.updateProjectionMatrix();
    root.position.set(
      (box.left + box.width / 2 - stage.left - width / 2) / pixelsPerUnit,
      (stage.top + height / 2 - box.top - box.height / 2) / pixelsPerUnit + CENTRE_LIFT,
      0,
    );

    const onScreen = SQUID_HEIGHT * pixelsPerUnit;
    // The mark is drawn with a heavy line; so is this.
    const outline = MathUtils.clamp(onScreen / 64, 3, 12);
    uniforms.uOutline.value = (outline * 2 * half) / height;
    uniforms.uCell.value = MathUtils.clamp(onScreen / 100, 4, 8) * ratio;
    dirty = true;
  }

  const resize = new ResizeObserver(layout);
  resize.observe(host);
  resize.observe(berth);
  layout();

  // --- input -------------------------------------------------------------

  const touch = () => {
    idle = 0;
    dirty = true;
  };

  let pointer = -1;
  let lastX = 0;
  let lastY = 0;
  let lastMove = 0;
  let travel = 0;

  const onPointerDown = (event: PointerEvent) => {
    if (event.button !== 0) return;
    pointer = event.pointerId;
    canvas.setPointerCapture(pointer);
    dragging = true;
    lastX = event.clientX;
    lastY = event.clientY;
    lastMove = event.timeStamp;
    travel = 0;
    yawSpeed = 0;
    pitchSpeed = 0;
    touch();
  };

  const onPointerMove = (event: PointerEvent) => {
    if (event.pointerId !== pointer) return;
    const dx = event.clientX - lastX;
    const dy = event.clientY - lastY;
    const dt = Math.max(1, event.timeStamp - lastMove) / 1000;
    lastX = event.clientX;
    lastY = event.clientY;
    lastMove = event.timeStamp;
    travel += Math.abs(dx) + Math.abs(dy);

    yaw += dx * 0.009;
    pitch += dy * 0.004;
    // Remember the speed of the last stroke so letting go keeps it turning.
    yawSpeed = MathUtils.lerp(yawSpeed, (dx * 0.009) / dt, 0.5);
    pitchSpeed = MathUtils.lerp(pitchSpeed, (dy * 0.004) / dt, 0.5);
    touch();
  };

  const onPointerUp = (event: PointerEvent) => {
    if (event.pointerId !== pointer) return;
    pointer = -1;
    dragging = false;
    if (event.type === "pointercancel") {
      yawSpeed = 0;
      pitchSpeed = 0;
    } else if (travel < 6) {
      // A press that never became a drag is a poke.
      yawSpeed = 0;
      pitchSpeed = 0;
      squirt();
    } else if (event.timeStamp - lastMove > 80) {
      yawSpeed = 0;
      pitchSpeed = 0;
    }
    touch();
  };

  const onKeyDown = (event: KeyboardEvent) => {
    const turns: Record<string, [number, number]> = {
      ArrowLeft: [-2.2, 0],
      ArrowRight: [2.2, 0],
      ArrowUp: [0, -1.1],
      ArrowDown: [0, 1.1],
    };
    const turn = turns[event.key];
    if (turn) {
      yawSpeed = turn[0];
      pitchSpeed = turn[1];
    } else if (event.key === "Enter" || event.key === " ") {
      squirt();
    } else {
      return;
    }
    event.preventDefault();
    touch();
  };

  canvas.addEventListener("pointerdown", onPointerDown);
  canvas.addEventListener("pointermove", onPointerMove);
  canvas.addEventListener("pointerup", onPointerUp);
  canvas.addEventListener("pointercancel", onPointerUp);
  canvas.addEventListener("keydown", onKeyDown);

  // --- loop --------------------------------------------------------------

  let frame = 0;
  let running = false;
  let previous = 0;

  const tick = (now: number) => {
    frame = requestAnimationFrame(tick);
    const dt = Math.min(0.05, (now - previous) / 1000);
    previous = now;
    if (reduced && !dirty && settled()) return;
    dirty = false;
    step(dt);
    renderer.render(scene, camera);
  };

  return {
    setRunning(next) {
      if (next === running) return;
      running = next;
      if (running) {
        previous = performance.now();
        dirty = true;
        frame = requestAnimationFrame(tick);
      } else {
        cancelAnimationFrame(frame);
      }
    },
    setReducedMotion(next) {
      reduced = next;
      dirty = true;
    },
    dispose() {
      cancelAnimationFrame(frame);
      running = false;
      resize.disconnect();
      canvas.removeEventListener("pointerdown", onPointerDown);
      canvas.removeEventListener("pointermove", onPointerMove);
      canvas.removeEventListener("pointerup", onPointerUp);
      canvas.removeEventListener("pointercancel", onPointerUp);
      canvas.removeEventListener("keydown", onKeyDown);
      for (const geometry of disposables) geometry.dispose();
      ink.dispose();
      renderer.dispose();
    },
  };
}
