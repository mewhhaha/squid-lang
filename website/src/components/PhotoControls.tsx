import type { Adjustment, PhotoAction, PhotoStatus } from "../games/drive/photograph";

export function PhotoControls({
  state,
  act,
}: {
  state: PhotoStatus;
  act: (action: PhotoAction) => void;
}) {
  const mounted = state.view >= 3;
  const meter = state.samples / state.total;
  const shot = state.ready;
  const setting = (key: Adjustment, label: string, value: string, hint: string) => (
    <button
      type="button"
      onClick={() => act(key)}
      aria-pressed={key === state.adjustment}
      aria-label={label + " " + value}
      title={hint}
    >
      <small>{label}</small>
      {value}
    </button>
  );
  const adjustment =
    state.adjustment === "stop"
      ? "f-number"
      : state.adjustment === "ev"
        ? "exposure"
        : state.adjustment === "focus"
          ? "focus distance"
          : "focal length";
  return (
    <div
      className="photo-controls"
      role="toolbar"
      tabIndex={-1}
      aria-label="Photograph"
      onPointerDown={(event) => event.preventDefault()}
      onKeyDown={(event) => {
        if (event.code === "Escape" || event.code === "KeyO") act("toggle");
      }}
    >
      <div className="photo-line">
        <div className="photo-meter">
          <svg width="26" height="26" viewBox="0 0 32 32" aria-hidden="true">
            <circle cx="16" cy="16" r="13" fill="none" stroke="#fff4" strokeWidth="3" />
            <circle
              cx="16"
              cy="16"
              r="13"
              fill="none"
              stroke="currentColor"
              strokeWidth="3"
              pathLength="1"
              strokeDasharray={meter + " 1"}
              transform="rotate(-90 16 16)"
            />
            <path d="M13 10h6l1 2h4v10H8V12h4z" fill="#fff" />
            <circle cx="16" cy="17" r="3.3" fill="#152021" />
          </svg>
          <div>
            <small>Photo</small>
            {shot ? "Ready" : meter === 1 ? "PNG" : Math.round(meter * 100) + "%"}
          </div>
        </div>
        <button
          type="button"
          className="photo-hide"
          aria-label="Hide controls"
          title="H to hide, tap to show"
          onClick={() => act("hide")}
        >
          <svg
            width="20"
            height="20"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="1.8"
            aria-hidden="true"
          >
            <path d="M2 12Q12 -2 22 12Q12 26 2 12Z" />
            <circle cx="12" cy="12" r="3" />
            <path d="M3 3l18 18" />
          </svg>
        </button>
        <button
          type="button"
          className="photo-save"
          onClick={() => act("save")}
          disabled={!state.printable}
          title={
            shot ? "Enter to save the finished photo" : "Wait for Ready to save at full quality"
          }
        >
          <svg
            width="17"
            height="17"
            viewBox="0 0 20 20"
            fill="none"
            stroke="currentColor"
            strokeWidth="2"
            aria-hidden="true"
          >
            <path d="M10 1v12m-5-5 5 5 5-5M2 13v5h16v-5" />
          </svg>
          {state.printable && !shot ? "Save draft" : "Save PNG"}
        </button>
        <button
          type="button"
          className="photo-return"
          onClick={() => act("toggle")}
          title="O to resume"
        >
          Resume
        </button>
      </div>
      <div className="photo-bottom">
        <div className="photo-tips">
          <span>{mounted ? "Drag to aim" : "Drag to orbit"}</span>
          <span>{mounted ? "Scroll to zoom" : "Scroll to move"}</span>
          <span>{state.fixed ? "C changes view" : "Click to focus"}</span>
          <span>{mounted ? "C changes view" : "Shift + drag to pan"}</span>
        </div>
        <div className="photo-strip">
          <button type="button" onClick={() => act("cycle")} title="C to change view">
            <small>View</small>
            {state.label}
          </button>
          {setting("lens", "Lens", state.millimetres + " mm", "Lens · [ and ]")}
          {!state.fixed &&
            setting("stop", "Aperture", "ƒ/" + state.stop, "Q and E change aperture")}
          {!state.fixed &&
            setting(
              "focus",
              state.auto ? "Auto" : "Focus",
              state.focus >= 249 ? "∞" : state.focus.toFixed(state.focus < 10 ? 2 : 1) + " m",
              "Click a subject or use , and . · Select twice for auto",
            )}
          {setting(
            "ev",
            "Light",
            (state.ev > 0 ? "+" : "") + state.ev.toFixed(1) + " EV",
            "Z and X change exposure",
          )}
          <button type="button" aria-label={"Decrease " + adjustment} onClick={() => act("less")}>
            −
          </button>
          <button type="button" aria-label={"Increase " + adjustment} onClick={() => act("more")}>
            +
          </button>
          <button
            type="button"
            className="photo-reset"
            aria-label="Reset camera"
            title="R to reset"
            onClick={() => act("reset")}
          >
            <svg
              width="18"
              height="18"
              viewBox="0 0 20 20"
              fill="none"
              stroke="currentColor"
              strokeWidth="2"
              aria-hidden="true"
            >
              <path d="M3 2v6h6M3 8a7 7 0 1 1 1 6" />
            </svg>
          </button>
        </div>
      </div>
    </div>
  );
}
