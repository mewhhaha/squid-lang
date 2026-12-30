import { useEffect, useRef, useState } from "react";

// The shelf can put several games in the same viewport. Give the decoder
// to the pointer or keyboard first, then to the most visible touch card.
type Switch = (on: boolean) => void;
const requests = new Map<Switch, number>();
let current: Switch | undefined;

function request(show: Switch, priority: number) {
  requests.delete(show);
  if (priority > 0) requests.set(show, priority);
  let next: Switch | undefined;
  let best = 0;
  for (const [candidate, score] of requests) {
    if (score > best || (score === best && (score > 1 || candidate === current))) {
      next = candidate;
      best = score;
    }
  }
  if (current === next) return;
  current?.(false);
  current = next;
  current?.(true);
}

type Props = { name: string; src: string; portrait?: string };

/** A silent recording over the poster. Leave the launch button or link underneath accessible. */
export function Preview({ name, src, portrait }: Props) {
  const ref = useRef<HTMLVideoElement>(null);
  const [state, setState] = useState<"poster" | "playing" | "paused">("poster");

  useEffect(() => {
    const video = ref.current;
    const host = video?.parentElement;
    if (!video || !host) return;

    const events = new AbortController();
    const { signal } = events;
    const motion = matchMedia("(prefers-reduced-motion: reduce)");
    const touch = matchMedia("(hover: none)");
    const tall = matchMedia("(orientation: portrait)");
    const connection = (navigator as Navigator & { connection?: { saveData?: boolean } })
      .connection;
    let over = !touch.matches && host.matches(":hover");
    let focused = !!host.querySelector(":focus-visible");
    let fraction = 0;

    const show = (on: boolean) => {
      if (on) {
        video.muted = true;
        video.src = portrait && tall.matches ? portrait : src;
        // A browser can refuse playback. The poster and the real game still work.
        video.play().catch(() => {});
      } else {
        video.pause();
        video.removeAttribute("src");
        video.load();
        setState("poster");
      }
    };
    const update = () => {
      const visible = fraction > 0 && !document.hidden && !motion.matches && !connection?.saveData;
      const priority = over || focused ? 2 : touch.matches && fraction >= 0.5 ? fraction : 0;
      request(show, visible ? priority : 0);
    };
    const observer = new IntersectionObserver(
      ([entry]) => {
        fraction = entry?.intersectionRatio ?? 0;
        update();
      },
      { threshold: [0, 0.5, 0.75, 1] },
    );
    observer.observe(video);
    host.addEventListener(
      "pointerenter",
      (event) => {
        over = event.pointerType !== "touch";
        update();
      },
      { signal },
    );
    host.addEventListener(
      "pointerleave",
      () => {
        over = false;
        update();
      },
      { signal },
    );
    host.addEventListener(
      "focusin",
      (event) => {
        focused = event.target instanceof Element && event.target.matches(":focus-visible");
        update();
      },
      { signal },
    );
    host.addEventListener(
      "focusout",
      (event) => {
        if (event.relatedTarget instanceof Node && host.contains(event.relatedTarget)) return;
        focused = false;
        update();
      },
      { signal },
    );
    document.addEventListener("visibilitychange", update, { signal });
    motion.addEventListener("change", update, { signal });
    touch.addEventListener("change", update, { signal });
    if (portrait)
      tall.addEventListener(
        "change",
        () => {
          request(show, 0);
          update();
        },
        { signal },
      );
    return () => {
      events.abort();
      observer.disconnect();
      request(show, 0);
    };
  }, [src, portrait]);

  const toggle = () => {
    const video = ref.current;
    if (!video) return;
    if (video.paused) video.play().catch(() => setState("poster"));
    else {
      video.pause();
      setState("paused");
    }
  };
  return (
    <>
      <video
        className="preview"
        ref={ref}
        muted
        playsInline
        loop
        preload="none"
        aria-hidden="true"
        data-visible={state !== "poster" || undefined}
        onPlaying={(event) => {
          if (!event.currentTarget.paused) setState("playing");
        }}
        onError={() => setState("poster")}
      />
      {state !== "poster" && (
        <button
          type="button"
          className="preview-control"
          onClick={toggle}
          aria-label={`${state === "playing" ? "Pause" : "Resume"} ${name} preview`}
        >
          <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true" fill="currentColor">
            <path d={state === "playing" ? "M3 2h3.5v12H3zM9.5 2H13v12H9.5z" : "M3 1l11 7-11 7z"} />
          </svg>
        </button>
      )}
    </>
  );
}
