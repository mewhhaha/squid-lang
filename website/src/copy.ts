// Copy buttons are plain `<button command="--copy" commandfor="id">` elements.
// One document listener serves all of them; the `<output>` after each button is
// both its visible confirmation and its live region.

const timers = new WeakMap<Element, number>();
let lastMessage = "";

function report(button: Element, copied: boolean): void {
  const tip = button.nextElementSibling;
  if (!tip) return;

  window.clearTimeout(timers.get(button));
  button.removeAttribute("data-copied");
  button.removeAttribute("data-failed");
  tip.textContent = "";

  // VoiceOver stays silent on a message it has just read, so make a repeat differ invisibly.
  let message = copied ? "Copied" : "Copy failed";
  if (message === lastMessage) message += " ";
  lastMessage = message;

  button.setAttribute(copied ? "data-copied" : "data-failed", "");
  requestAnimationFrame(() => (tip.textContent = message));
  timers.set(
    button,
    window.setTimeout(() => {
      button.removeAttribute("data-copied");
      button.removeAttribute("data-failed");
      tip.textContent = "";
    }, 2000),
  );
}

async function copy(button: Element, target: HTMLElement): Promise<void> {
  const text = target.innerText.trim();
  if (!text) return;
  try {
    await navigator.clipboard.writeText(text);
    report(button, true);
  } catch {
    report(button, false);
  }
}

if ("CommandEvent" in window) {
  // `command` events do not bubble, so listen while they are captured.
  document.addEventListener(
    "command",
    (event) => {
      const { command, source } = event as CommandEvent;
      if (command === "--copy" && source && event.target instanceof HTMLElement) {
        void copy(source, event.target);
      }
    },
    true,
  );
} else {
  // Browsers without invoker commands get the same behaviour from a click.
  document.addEventListener("click", (event) => {
    if (event.defaultPrevented || !(event.target instanceof Element)) return;
    const button = event.target.closest('button[command="--copy"]');
    const target = document.getElementById(button?.getAttribute("commandfor") ?? "");
    if (button && target) void copy(button, target);
  });
}
