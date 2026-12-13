import { type CSSProperties, useEffect, useRef, useState } from "react";

import measurements from "../measurements.json";

const RUNNERS = Object.entries(measurements.buildCpuMs).map(([name, ms]) => ({ name, ms }));

const SLOWEST = Math.max(...RUNNERS.map((runner) => runner.ms));

/**
 * The three compilers as bars that grow at one speed and stop when their build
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
        Squid 0.11.1, Rust and C++. Build CPU time from source to native code, geometric mean across
        16 programs. The animation takes 20 ms per CPU millisecond.
      </figcaption>
    </figure>
  );
}
