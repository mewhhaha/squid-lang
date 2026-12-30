import { useEffect, useRef, useState } from "react";
import type { PlanetsScene } from "../planets/scene";
import orbit from "../planets/planets.mp4";
import portrait from "../planets/planets-narrow.mp4";
import { Preview } from "./Preview";

/**
 * A small solar system, drawn by a Squid program compiled to WebAssembly. The
 * program and the code that runs it load when the section is about to be seen,
 * and stop drawing whenever the browser is not showing it.
 */
export function Planets() {
  const hostRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [status, setStatus] = useState<"loading" | "ready" | "failed">("loading");
  const [interactive, setInteractive] = useState(false);

  useEffect(() => {
    const host = hostRef.current;
    const canvas = canvasRef.current;
    if (!host || !canvas) return;

    let scene: PlanetsScene | undefined;
    let cancelled = false;
    let started = false;
    let near = false;
    let skipped = false;
    let live = false;
    const motion = window.matchMedia("(prefers-reduced-motion: reduce)");

    // Both recordings turn exactly once around the initial system. Pick up
    // that angle on the first drag without requiring a separate launch click.
    const takeOver = (event?: PointerEvent) => {
      if (!scene || live || (event?.pointerType === "mouse" && event.button !== 0)) return;
      live = true;
      const clip = host.querySelector<HTMLVideoElement>("video[data-visible]");
      if (clip && clip.duration > 0) scene.turnBy((2 * Math.PI * clip.currentTime) / clip.duration);
      scene.setRunning(near && !skipped);
      setInteractive(true);
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key.startsWith("Arrow") || event.key === "Enter" || event.key === " ") takeOver();
    };
    canvas.addEventListener("pointerdown", takeOver);
    canvas.addEventListener("keydown", onKey);

    const start = () => {
      if (started) return;
      started = true;
      import("../planets/scene")
        .then(({ startPlanets }) => startPlanets(canvas, host, { reducedMotion: motion.matches }))
        .then(
          (ready) => {
            if (cancelled) return ready.dispose();
            scene = ready;
            setStatus("ready");
          },
          () => setStatus("failed"),
        );
    };

    // Fetch the program when the section comes near, and draw only while it is in view.
    const observer = new IntersectionObserver(
      ([entry]) => {
        near = entry?.isIntersecting ?? true;
        if (near) start();
        scene?.setRunning(live && near && !skipped);
      },
      { rootMargin: "300px" },
    );
    observer.observe(host);

    // Where the browser reports that it has stopped rendering the section, stop then too.
    const onSkip = (event: Event) => {
      skipped = (event as ContentVisibilityAutoStateChangeEvent).skipped;
      scene?.setRunning(live && near && !skipped);
    };
    host.addEventListener("contentvisibilityautostatechange", onSkip);

    const onMotion = () => scene?.setReducedMotion(motion.matches);
    motion.addEventListener("change", onMotion);

    return () => {
      cancelled = true;
      canvas.removeEventListener("pointerdown", takeOver);
      canvas.removeEventListener("keydown", onKey);
      host.removeEventListener("contentvisibilityautostatechange", onSkip);
      observer.disconnect();
      motion.removeEventListener("change", onMotion);
      scene?.dispose();
    };
  }, []);

  return (
    <div className="planets" ref={hostRef} data-status={status}>
      <canvas
        ref={canvasRef}
        tabIndex={status === "ready" ? 0 : -1}
        // oxlint-disable-next-line jsx-a11y/prefer-tag-over-role -- a canvas is the picture here; there is no img to prefer
        role="img"
        aria-label="A small solar system in pixel art: a sun, four planets with seas and forests, a ringed giant, and their moons, all in orbit. Drag it, or use the arrow keys, to turn the view. Poke it, or press Enter, to deal a new system."
      />
      {!interactive && status === "ready" && (
        <Preview src={orbit} portrait={portrait} name="Planets" />
      )}
      {status === "failed" && <p className="planets-dry">The planets could not be loaded.</p>}
    </div>
  );
}
