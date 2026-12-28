import { useCallback, useEffect, useRef, useState, type CSSProperties } from "react";
import type { GameInfo, PadButton } from "../games/catalogue";
import type { RoadPanel, RoadStatus, Session } from "../games/guest";
import { PhotoControls } from "./PhotoControls";
import type { PhotoAction, PhotoStatus } from "../games/drive/photograph";
import { TouchPad, type PadSignal } from "../games/drive/thumb";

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
  const [progress, setProgress] = useState(0);
  const [road, setRoad] = useState<RoadStatus>();
  const [photo, setPhoto] = useState<PhotoStatus>();
  const capture = (action: PhotoAction) => {
    sessionRef.current?.then((session) => session.photo?.(action)).catch(() => {});
  };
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
        start(canvas, url, {
          seed,
          onRest: setResting,
          onFail: () => setStatus("failed"),
          onRoad: setRoad,
          onPhoto: setPhoto,
          onProgress: setProgress,
          signal,
        }),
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

  // The thumb controls appear after the first frame and can run
  // below a short viewport. Bring them into view once on play and
  // when turning a phone sideways. Leave normal page scrolling alone.
  useEffect(() => {
    const cabinet = gameRef.current;
    if (kind !== "road" || !begun || resting || status !== "ready" || !cabinet) return;
    const landscape = window.matchMedia("(pointer: coarse) and (orientation: landscape)");
    const fit = () => {
      if (!landscape.matches || document.fullscreenElement) return;
      const bounds = cabinet.getBoundingClientRect();
      if (bounds.top < 0 || bounds.bottom > window.innerHeight)
        window.scrollBy({
          top: bounds.top + (bounds.height - window.innerHeight) * 0.5,
          behavior: "instant",
        });
    };
    fit();
    landscape.addEventListener("change", fit);
    return () => landscape.removeEventListener("change", fit);
  }, [begun, kind, resting, status]);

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
  const panel = kind === "road" && begun ? (road?.panel ?? "garage") : undefined;
  const selection = road ? roadCars[road.car] : undefined;
  const practice = road?.school;
  const descent = road?.descent;
  const review = panel === "review" || panel === "summary";
  return (
    <div
      className="game"
      ref={gameRef}
      data-road={panel}
      data-photo={photo ? true : undefined}
      data-status={status}
      data-playing={!waiting || undefined}
    >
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
          aria-label={selection ? `Apex Ink, ${selection}, ${panel}` : game.alt}
        />
        {photo && !photo.hidden && !waiting && status === "ready" && (
          <PhotoControls state={photo} act={capture} />
        )}
        {waiting && status !== "failed" && (
          <button type="button" className="game-play" onClick={play}>
            <span>{begun ? "Keep playing" : `Play ${game.name}`}</span>
          </button>
        )}
        {begun &&
          status === "loading" &&
          (panel ? (
            <div className="road-loading">
              <strong>
                {progress < 0.2
                  ? "Loading materials"
                  : progress < 0.67
                    ? "Building the forest"
                    : "Lighting the stage"}
              </strong>
              <progress max={1} value={progress} aria-label="Preparing the rally" />
            </div>
          ) : (
            <output className="game-wait">{game.name} is getting ready</output>
          ))}
        {status === "failed" && (
          <p className="game-dry">
            {game.name} could not start here.
            {kind !== "screen" && " It needs a browser with WebGL 2."}
          </p>
        )}
      </div>
      {begun && !photo && (!panel || (!waiting && status === "ready")) && (
        <Pad
          canvas={canvasRef}
          move={game.move}
          act={
            practice
              ? game.act.map((b) =>
                  b.button === 128
                    ? { label: "Retry", name: "Retry this exercise", button: 128 }
                    : b,
                )
              : game.act
          }
          panel={panel}
          entry={practice?.entry ?? "open"}
          times={!!(road?.result?.times || descent?.splits)}
          event={descent ? "descent" : road?.duel ? "duel" : "laps"}
          manual={panel === "race" && road?.manual === true}
        />
      )}
      {photo && (
        <output className="road-sr">
          {selection}, photo mode. C changes view. The arrows orbit, plus and minus move the camera.
          Brackets change the lens, Q and E the aperture, comma and period the focus, Z and X the
          exposure. H hides or shows the controls. Enter saves a PNG. O resumes.
        </output>
      )}
      {!photo && selection && (
        <output className="road-sr">
          {selection}, {road?.cup ? "Drift Cup" : "Factory"}, {isReplay(panel) ? "replay" : panel},{" "}
          {road?.manual ? "manual" : "automatic"}, assists {road?.assisted ? "on" : "off"}.
          {panel === "garage" &&
            (descent
              ? " X switches to two laps."
              : road?.duel
                ? " X switches to a solo descent."
                : " Two laps. X switches to a duel.")}
          {road?.duel && (
            <>
              {` Duel against the ${roadCars[road.duel.rival]} over 1.30 kilometres.`}
              {panel === "race" &&
                road.duel.metres >= 100 &&
                ` At ${road.duel.metres} metres, ${Math.abs(road.duel.gap) < 0.005 ? "level" : Math.abs(road.duel.gap).toFixed(2) + " seconds " + (road.duel.gap < 0 ? "ahead" : "behind")}.`}
            </>
          )}
          {descent && (
            <>
              {" "}
              North Pass. One kilometre downhill.
              {panel === "garage" &&
                (descent.previous > 0
                  ? " Best time in this car " + descent.previous.toFixed(3) + " seconds."
                  : " Set your first time in this car.")}
              {descent.ghost !== undefined &&
                ` Best-run ghost ${descent.ghost ? "on" : "off"}. B toggles the ghost.`}
              {panel === "race" &&
                descent.metres >= 250 &&
                ` At ${descent.metres} metres` +
                  (descent.previous > 0
                    ? ", " + difference(descent.gap) + " against your best time."
                    : ".")}
            </>
          )}
          {practice && (
            <>
              {" "}
              Drift School, {lessons[practice.lesson - 1]}.
              {practice.entry === "clipping"
                ? " Clipping. Slide past each amber post with the nose and each blue post with the tail. Stay within 1.2 metres without touching. Catch each slide to bank points."
                : practice.entry === "tandem"
                  ? " Tandem. Follow the lead car without contact. Match the slide angle and line for at least three metres per bend, catch each slide and finish within fourteen metres."
                  : practice.entry === "open"
                    ? " Open entry."
                    : practice.entry === "kick"
                      ? " Footwork. Hold the gas and dip the clutch with Shift, then release it. Leave the handbrake alone."
                      : " Footwork. Steer left, turn right and lift off the gas. Leave the handbrake alone."}
              {panel === "school" &&
                " Choose an exercise with left and right. B cycles through Open, Footwork, Tandem and Clipping. V shows a gold run. Enter starts a rolling run."}
              {(panel === "example" || panel === "slow") &&
                ` Watching a gold run at ${panel === "slow" ? "half" : "full"} speed. Space changes speed. Enter starts your attempt. V returns to the lessons.`}
              {review &&
                (practice.entry === "clipping"
                  ? ` ${medals[practice.grade]}. ${practice.credit.toFixed(0)} points.`
                  : practice.entry === "tandem"
                    ? ` ${medals[practice.grade]}. ${practice.credit.toFixed(1)} matched metres.`
                    : ` ${medals[practice.grade]}. ${practice.credit.toFixed(2)} seconds of drift credit.`)}
              {practice.best > 0 && ` Best medal in this car is ${medals[practice.best]}.`}
            </>
          )}
          {isReplay(panel) &&
            ` Watching your run at ${panel === "replay-half" ? "half" : "full"} speed. Space changes speed. T shows tyre and brake temperatures, pressure and slip. Use the arrow keys to jump between highlights.`}
          {road?.result && (
            <>
              {" "}
              {descent ? (
                <>
                  {road.result.time.toFixed(3)} seconds.
                  {descent.previous > 0
                    ? " " + difference(descent.gap) + " against your previous best."
                    : " First time recorded."}
                  {descent.splits ? (
                    <>
                      {descent.splits.map((split, i) => (
                        <span key={split.raw}>
                          {` ${250 * (i + 1)} metres in ${split.time.toFixed(3)} seconds.`}
                          {road.cup && ` Road time ${split.raw.toFixed(3)} seconds.`}
                          {split.previous > 0 &&
                            " " + difference(split.time - split.previous) + "."}
                        </span>
                      ))}{" "}
                      C returns to your result.
                    </>
                  ) : (
                    " C shows your split times."
                  )}
                </>
              ) : (
                <>
                  Place {road.result.place} of {road.duel ? 2 : 6} in {road.result.time.toFixed(3)}{" "}
                  seconds.
                </>
              )}
              {road.cup &&
                ` ${road.result.slides} drifts saved ${road.result.credit.toFixed(2)} seconds.`}
              {road.cup && !descent && ` Position on the road ${road.result.road}.`}
              {road.result.times ? (
                <>
                  {" "}
                  Standings.
                  {road.result.times.map((row, i) => (
                    <span key={row.car}>
                      {row.road === 0
                        ? ` ${roadCars[row.car]} still on stage.`
                        : ` ${i + 1}. ${roadCars[row.car]}, ${row.final.toFixed(3)} seconds.` +
                          (road.cup
                            ? ` Crossed in position ${row.road} at ${row.time.toFixed(3)} seconds. ${row.slides} drifts saved ${row.credit.toFixed(2)} seconds.`
                            : "")}
                    </span>
                  ))}{" "}
                  C returns to your result.
                </>
              ) : (
                !descent && " C shows the standings."
              )}
            </>
          )}
        </output>
      )}
      <div
        className="game-bar"
        onPointerDown={(event) => {
          // A pointer should be able to mute or enlarge a rally without
          // leaving the wheel. Keyboard users can still tab out to pause.
          if (panel && !waiting) event.preventDefault();
        }}
      >
        <button type="button" aria-pressed={muted} onClick={() => mute(!muted)}>
          {muted ? "Sound is off" : "Sound is on"}
        </button>
        {panel && !waiting && status === "ready" && (
          <button
            type="button"
            className={photo ? undefined : "photo-launch"}
            title={photo ? "Reset the shot" : "O to take a photograph"}
            onClick={() => capture(photo ? (photo.hidden ? "hide" : "reset") : "toggle")}
          >
            {photo ? (photo.hidden ? "Controls" : "Reset photo") : "Photo"}
          </button>
        )}
        {panel && !waiting && status === "ready" && (
          <button type="button" onClick={() => canvasRef.current?.blur()}>
            Pause
          </button>
        )}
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

const roadCars = [
  "Toyota Sprinter Trueno",
  "BMW 325i",
  "Volkswagen Golf GTI",
  "Ford Escort RS2000",
  "Peugeot 205 GTI",
  "Trabant 601",
];
const lessons = [
  "Sweeper, catch a right slide",
  "Switchback, link a right and a left",
  "Hairpin, catch all three turns",
];
const medals = ["Try again", "bronze", "silver", "gold"];
const drills: PadButton[] = [
  { label: "←", name: "Previous exercise", button: 1 },
  { label: "→", name: "Next exercise", button: 2 },
];
const browse: PadButton[] = [
  { label: "←", name: "Previous car", button: 1 },
  { label: "→", name: "Next car", button: 2 },
];
const exampleView: PadButton[] = [
  { label: "View", name: "Change camera", button: 32 },
  { label: "Restart", name: "Restart the example", button: 128 },
];
const replayView: PadButton[] = [
  { label: "←", name: "Previous race highlight", button: 1 },
  { label: "→", name: "Next race highlight", button: 2 },
  { label: "View", name: "Change replay camera", button: 32 },
  {
    label: "Tyres",
    name: "Toggle tyre and brake temperatures, pressures and slip",
    button: 2097152,
  },
  { label: "HUD", name: "Toggle replay display", button: 256 },
];
function isReplay(panel: RoadPanel | undefined) {
  return panel === "replay" || panel === "replay-half";
}
type RoadEvent = "laps" | "duel" | "descent";
function difference(gap: number) {
  return Math.abs(gap) < 0.0005
    ? "level"
    : Math.abs(gap).toFixed(3) + " seconds " + (gap < 0 ? "ahead" : "behind");
}

function options(panel: RoadPanel, times: boolean, event: RoadEvent): PadButton[] {
  if (panel === "school" || panel === "review" || panel === "summary")
    return [
      { label: "Cars", name: "Return to garage", button: 1024 },
      ...(panel === "review"
        ? [{ label: "Replay", name: "Replay your exercise", button: 2048 }]
        : panel === "school"
          ? [{ label: "Watch", name: "Watch a gold run", button: 2048 }]
          : []),
      {
        label: panel === "school" ? "Start" : "Retry",
        name: panel === "school" ? "Start exercise" : "Retry exercise",
        button: 64,
      },
    ];
  const slow = panel === "slow" || panel === "replay-half";
  const speed = {
    label: slow ? "1×" : "½×",
    name: slow ? "Full speed" : "Half speed",
    button: 16,
  };
  if (panel === "example" || panel === "slow")
    return [
      { label: "Back", name: "Back to the lessons", button: 2048 },
      speed,
      { label: "My turn", name: "Start my attempt", button: 64 },
    ];
  if (isReplay(panel))
    return [
      speed,
      { label: "Restart", name: "Restart replay", button: 128 },
      { label: "Results", name: "Return to results", button: 2048 },
    ];
  return [
    ...(panel === "garage"
      ? [
          { label: "View", name: "Change camera", button: 32 },
          { label: "Watch", name: "Watch a race", button: 2048 },
          { label: "Drill", name: "Drift School", button: 8388608 },
        ]
      : [{ label: "Cars", name: "Return to garage", button: 1024 }]),
    ...(panel === "results" || panel === "finish"
      ? [
          {
            label: times ? "Back" : "Times",
            name: times
              ? "Show your result"
              : event === "descent"
                ? "Show downhill split times"
                : "Show all race times",
            button: 32,
          },
        ]
      : []),
    ...(panel === "results" ? [{ label: "Replay", name: "Replay your race", button: 2048 }] : []),
    {
      label:
        panel === "results" || panel === "finish"
          ? "Retry"
          : event === "descent"
            ? "Run"
            : event === "duel"
              ? "Duel"
              : "Race",
      name:
        panel === "results" || panel === "finish"
          ? "Retry race"
          : event === "descent"
            ? "Start descent"
            : event === "duel"
              ? "Start duel"
              : "Start race",
      button: 64,
    },
  ];
}

type PadProps = {
  entry: NonNullable<RoadStatus["school"]>["entry"];
  times: boolean;
  event: RoadEvent;
  panel?: RoadPanel | undefined;
  manual: boolean;
  canvas: React.RefObject<HTMLCanvasElement | null>;
  move: PadButton[];
  act: PadButton[];
};

/** Buttons for thumbs. Only shown where the pointer is a finger. */
function Pad({ canvas, move, act, panel, manual, times, entry, event: course }: PadProps) {
  const menu = panel && panel !== "race";
  const example = panel === "example" || panel === "slow";
  const school = panel === "school" || panel === "review" || panel === "summary";
  const [touches] = useState(() => new TouchPad());
  useEffect(() => {
    const target = canvas.current;
    if (panel !== "race" || !target) return;
    const clear = () => touches.clear();
    target.addEventListener("blur", clear);
    return () => {
      target.removeEventListener("blur", clear);
      clear();
    };
  }, [canvas, panel, touches]);
  const press = (detail: PadSignal) =>
    canvas.current?.dispatchEvent(new CustomEvent("pad", { detail }));
  const release = (button: number, pointer: number) => {
    touches.release(pointer);
    press({ button, held: false, pointer });
  };
  const key = ({ label, name, button }: PadButton) => (
    <button
      type="button"
      key={name}
      data-button={button}
      aria-label={name}
      onPointerDown={(event) => {
        // Leave the focus on the game, or it would stop to wait.
        event.preventDefault();
        event.currentTarget.setPointerCapture(event.pointerId);
        if (panel === "race")
          touches.down(event.pointerId, event.currentTarget, button, event.clientX);
        press({ button, held: true, pointer: event.pointerId });
      }}
      onPointerMove={(event) => {
        const axis = touches.move(event.pointerId, event.clientX);
        if (axis !== undefined) press({ button, held: true, pointer: event.pointerId, axis });
      }}
      onPointerUp={(event) => release(button, event.pointerId)}
      onPointerCancel={(event) => release(button, event.pointerId)}
      onLostPointerCapture={(event) => release(button, event.pointerId)}
      onContextMenu={(event) => event.preventDefault()}
    >
      {label}
    </button>
  );
  return (
    <div className="pad" data-shift={manual ? "manual" : undefined}>
      <div className="pad-move">
        {(isReplay(panel)
          ? replayView
          : example
            ? exampleView
            : school
              ? [
                  ...drills,
                  {
                    label: "Entry",
                    name:
                      entry === "tandem"
                        ? "Switch to Clipping"
                        : entry === "clipping"
                          ? "Switch to Open entry"
                          : entry === "open"
                            ? "Switch to Footwork"
                            : "Switch to Tandem",
                    button: 4194304,
                  },
                ]
              : menu
                ? browse
                : move
        ).map(key)}
      </div>
      <div className="pad-act">
        {(menu ? options(panel, times, course) : act).map(key)}
        {manual && key({ label: "−", name: "Shift down", button: 262144 })}
        {manual && key({ label: "+", name: "Shift up", button: 524288 })}
      </div>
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
