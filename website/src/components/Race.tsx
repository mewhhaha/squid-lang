import { type CSSProperties, useEffect, useRef, useState } from "react";

import measurements from "../measurements.json";

const RUNNERS = [
  { name: "Edit", ms: measurements.editMs },
  { name: "Wasm", ms: measurements.coldMs },
  { name: "x64", ms: measurements.nativeMs },
];

const SLOWEST = Math.max(...RUNNERS.map((runner) => runner.ms));

/**
 * The three build times as bars that grow at one speed and stop when their build
 * is done, slowed down so the difference can be watched. It runs once, when it
 * scrolls into view, and stands finished for anyone who asked for less motion.
 */
export function Race() {
  const ref = useRef<HTMLOListElement>(null);
  const [state, setState] = useState<"waiting" | "running">("waiting");

  useEffect(() => {
    const list = ref.current;
    if (!list) return;
    const observer = new IntersectionObserver(
      ([entry]) => {
        if (!entry?.isIntersecting) return;
        setState("running");
        observer.disconnect();
      },
      { threshold: 0.7 },
    );
    observer.observe(list);
    return () => observer.disconnect();
  }, []);

  return (
    <figure className="race">
      <ol ref={ref} data-state={state}>
        {RUNNERS.map(({ name, ms }) => (
          <li key={name} style={{ "--ms": ms, "--share": ms / SLOWEST } as CSSProperties}>
            <span className="race-name">{name}</span>
            <span className="race-lane">
              <span className="race-bar" />
              <span className="race-time">{Math.round(ms)} ms</span>
            </span>
          </li>
        ))}
      </ol>
      <figcaption>
        Medians from 40 lighting changes with one worker and 11 fresh builds with automatic worker
        selection. The x64 time includes the Wasm build.
      </figcaption>
    </figure>
  );
}
