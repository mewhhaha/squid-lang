import { useEffect, useEffectEvent, useRef, useState } from "react";
import type { SquidScene } from "../squid/scene";
import { SquidMark } from "./SquidMark";

/**
 * The mascot. It renders two siblings for the hero to lay out: a canvas that
 * covers the whole hero, so a drag can start anywhere in it, and a berth that
 * says where the squid itself floats. The drawn mark fills the berth at once;
 * the 3D squid replaces it when its code arrives, and the mark stays if WebGL
 * is unavailable. `onPoke` is called when the visitor pokes the squid.
 */
export function SquidStage({ onPoke }: { onPoke: () => void }) {
  // The scene outlives any one render, so it calls whichever `onPoke` is current.
  const poke = useEffectEvent(onPoke);
  const hostRef = useRef<HTMLDivElement>(null);
  const berthRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [status, setStatus] = useState<"loading" | "ready" | "failed">("loading");

  useEffect(() => {
    const host = hostRef.current;
    const berth = berthRef.current;
    const canvas = canvasRef.current;
    if (!host || !berth || !canvas) return;

    let scene: SquidScene | undefined;
    let cancelled = false;
    let visible = true;
    const motion = window.matchMedia("(prefers-reduced-motion: reduce)");

    const show = (next: boolean) => {
      visible = next;
      scene?.setRunning(next);
    };

    // Stop drawing while the browser is skipping the stage. Where content-visibility
    // is missing, an intersection observer is a close enough stand-in.
    const onSkip = (event: Event) =>
      show(!(event as ContentVisibilityAutoStateChangeEvent).skipped);
    let observer: IntersectionObserver | undefined;
    if ("contentVisibility" in document.documentElement.style) {
      host.addEventListener("contentvisibilityautostatechange", onSkip);
    } else {
      observer = new IntersectionObserver(([entry]) => show(entry?.isIntersecting ?? true), {
        rootMargin: "200px",
      });
      observer.observe(host);
    }

    const onMotion = () => scene?.setReducedMotion(motion.matches);
    motion.addEventListener("change", onMotion);

    import("../squid/scene").then(
      ({ createSquidScene }) => {
        if (cancelled) return;
        try {
          scene = createSquidScene(canvas, host, berth, {
            reducedMotion: motion.matches,
            onPoke: () => poke(),
          });
          scene.setRunning(visible);
          setStatus("ready");
        } catch {
          setStatus("failed");
        }
      },
      () => setStatus("failed"),
    );

    return () => {
      cancelled = true;
      host.removeEventListener("contentvisibilityautostatechange", onSkip);
      observer?.disconnect();
      motion.removeEventListener("change", onMotion);
      scene?.dispose();
    };
  }, []);

  return (
    <>
      <div className="stage" ref={hostRef} data-status={status}>
        <canvas
          ref={canvasRef}
          tabIndex={status === "ready" ? 0 : -1}
          // oxlint-disable-next-line jsx-a11y/prefer-tag-over-role -- a canvas is the picture here; there is no img to prefer
          role="img"
          aria-label="The Squid mascot in 3D. Drag it, or use the arrow keys, to turn it around. Press Enter to poke it."
        />
      </div>
      <div className="berth" ref={berthRef}>
        {/* Cropped to the box the 3D squid is fitted to, so one takes the other's place without a jump. */}
        <SquidMark tone="solid" viewBox="57 15 389 486" />
      </div>
    </>
  );
}
