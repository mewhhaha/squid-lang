import { useCallback, useEffect, useRef, useState, type CSSProperties } from "react";
import type { GameInfo, PadButton } from "../games/catalogue";
import type { Session } from "../games/guest";

type Status = "idle" | "loading" | "ready" | "failed";

/**
 * One of the example games, on its own screen. It loads when it is about to be
 * seen and plays itself until somebody takes over. It stops whenever it is out
 * of sight, and when somebody who was playing looks elsewhere.
 */
export function Game({ game }: { game: GameInfo }) {
  const gameRef = useRef<HTMLDivElement>(null);
  const stageRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const sessionRef = useRef<Promise<Session> | undefined>(undefined);
  const abortRef = useRef<AbortController | undefined>(undefined);
  const mutedRef = useRef(false);
  const [status, setStatus] = useState<Status>("idle");
  const [begun, setBegun] = useState(false);
  const [resting, setResting] = useState(true);
  const [seen, setSeen] = useState(false);
  const [still, setStill] = useState(
    // The road is a lot of work for a graphics card, so it waits until somebody asks.
    () => game.kind === "road" || window.matchMedia("(prefers-reduced-motion: reduce)").matches,
  );
  const [muted, setMuted] = useState(false);
  const { url, kind } = game;

  const load = useCallback(() => {
    const canvas = canvasRef.current;
    if (!canvas) return undefined;
    if (!sessionRef.current) {
      setStatus("loading");
      const host =
        kind === "land"
          ? import("../games/land").then(({ startLand }) => startLand)
          : kind === "road"
            ? import("../games/drive").then(({ startDrive }) => startDrive)
            : import("../games/screen").then(({ startScreen }) => startScreen);
      abortRef.current = new AbortController();
      const { signal } = abortRef.current;
      const seed = Math.floor(Math.random() * 1_000_000);
      const starting = host.then((start) =>
        start(canvas, url, { seed, onRest: setResting, onFail: () => setStatus("failed"), signal }),
      );
      sessionRef.current = starting;
      starting.then(
        (session) => {
          session.setMuted(mutedRef.current);
          setStatus("ready");
        },
        () => setStatus("failed"),
      );
    }
    return sessionRef.current;
  }, [kind, url]);

  useEffect(() => {
    const stage = stageRef.current;
    if (!stage) return undefined;
    const observer = new IntersectionObserver(([entry]) => setSeen(entry?.isIntersecting ?? true), {
      threshold: 0.2,
    });
    observer.observe(stage);
    return () => observer.disconnect();
  }, []);

  useEffect(
    () => () => {
      abortRef.current?.abort();
      sessionRef.current?.then((session) => session.dispose()).catch(() => {});
      sessionRef.current = undefined;
    },
    [],
  );

  const running = seen && !(begun ? resting : still);
  useEffect(() => {
    if (seen && !still) load();
    sessionRef.current?.then((session) => session.setRunning(running)).catch(() => {});
  }, [load, running, seen, still]);

  const mute = (next: boolean) => {
    mutedRef.current = next;
    setMuted(next);
    sessionRef.current?.then((session) => session.setMuted(next)).catch(() => {});
  };

  const play = () => {
    setStill(false);
    setBegun(true);
    setResting(false);
    load()
      ?.then((session) => {
        session.setRunning(true);
        session.play();
      })
      .catch(() => {});
  };

  const waiting = !begun || resting;
  return (
    <div className="game" ref={gameRef} data-status={status} data-playing={!waiting || undefined}>
      <div
        className="game-stage"
        ref={stageRef}
        data-kind={kind}
        style={{ "--poster": `url("${game.poster}")` } as CSSProperties}
      >
        <canvas
          ref={canvasRef}
          tabIndex={begun ? 0 : -1}
          // oxlint-disable-next-line jsx-a11y/prefer-tag-over-role -- a canvas is the picture here; there is no img to prefer
          role={begun ? "application" : "img"}
          aria-label={game.alt}
        />
        {waiting && status !== "failed" && (
          <button type="button" className="game-play" onClick={play}>
            <span>{begun ? "Keep playing" : `Play ${game.name}`}</span>
          </button>
        )}
        {begun && status === "loading" && (
          <output className="game-wait">{game.name} is getting ready</output>
        )}
        {status === "failed" && (
          <p className="game-dry">
            {game.name} could not start here.
            {kind !== "screen" && " It needs a browser with WebGL 2."}
          </p>
        )}
      </div>
      {begun && <Pad canvas={canvasRef} move={game.move} act={game.act} />}
      <div className="game-bar">
        <button type="button" aria-pressed={muted} onClick={() => mute(!muted)}>
          {muted ? "Sound is off" : "Sound is on"}
        </button>
        {document.fullscreenEnabled && (
          <button
            type="button"
            onClick={() => {
              // All of the game, so that the buttons for thumbs come along.
              gameRef.current
                ?.requestFullscreen?.()
                .then(() => begun && play())
                .catch(() => {});
            }}
          >
            Full screen
          </button>
        )}
        {kind === "land" && (
          <button
            type="button"
            onClick={() => {
              if (!window.confirm("Throw this world away and make another?")) return;
              import("../games/land")
                .then(({ forgetLand }) => {
                  forgetLand();
                  window.location.reload();
                })
                .catch(() => {});
            }}
          >
            New world
          </button>
        )}
      </div>
    </div>
  );
}

type PadProps = {
  canvas: React.RefObject<HTMLCanvasElement | null>;
  move: PadButton[];
  act: PadButton[];
};

/** Buttons for thumbs. Only shown where the pointer is a finger. */
function Pad({ canvas, move, act }: PadProps) {
  const press = (button: number, held: boolean) =>
    canvas.current?.dispatchEvent(new CustomEvent("pad", { detail: { button, held } }));
  const key = ({ label, name, button }: PadButton) => (
    <button
      type="button"
      key={name}
      aria-label={name}
      onPointerDown={(event) => {
        // Leave the focus on the game, or it would stop to wait.
        event.preventDefault();
        event.currentTarget.setPointerCapture(event.pointerId);
        press(button, true);
      }}
      onPointerUp={() => press(button, false)}
      onPointerCancel={() => press(button, false)}
      onContextMenu={(event) => event.preventDefault()}
    >
      {label}
    </button>
  );
  return (
    <div className="pad">
      <div className="pad-move">{move.map(key)}</div>
      <div className="pad-act">{act.map(key)}</div>
    </div>
  );
}

/** How long, how fast and how big: all three measured by scripts/games.mjs. */
export function Tally({
  lines,
  buildMs,
  bytes,
}: {
  lines: number;
  buildMs: number;
  bytes: number;
}) {
  return (
    <dl className="tally">
      <div>
        <dt>{lines.toLocaleString("en")}</dt>
        <dd>lines of Squid</dd>
      </div>
      <div>
        <dt>{buildMs} ms</dt>
        <dd>to compile them</dd>
      </div>
      <div>
        <dt>{Math.round(bytes / 1024)} KiB</dt>
        <dd>of WebAssembly</dd>
      </div>
    </dl>
  );
}
