import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import samples from "virtual:tour-samples";
import { languages, type LanguageId, type TourId } from "../content/tour";
import { Code } from "./Code";

type CompareProps = {
  id: TourId;
  /** What the code does, to finish the sentence "Squid code that ...". */
  what: string;
  /** What to notice in each of the other languages' versions. */
  notes: Record<Exclude<LanguageId, "squid">, ReactNode>;
};

const isLanguage = (id: string | undefined): id is LanguageId =>
  languages.some((language) => language.id === id);

/**
 * One piece of code in three languages, on tabs, Squid in front. Each section
 * keeps its own choice, so the tour reads in Squid unless you ask otherwise.
 */
export function Compare({ id, what, notes }: CompareProps) {
  const base = useId();
  const rootRef = useRef<HTMLDivElement>(null);
  const [selected, setSelected] = useState<LanguageId>("squid");

  // Arrow keys move between the tabs through `focusgroup`. Browsers without it get the polyfill.
  useEffect(() => {
    const root = rootRef.current;
    if (!root || Object.hasOwn(HTMLElement.prototype, "focusGroup")) return;
    let wanted = true;
    void import("@microsoft/focusgroup-polyfill/shadowless").then(({ polyfill }) => {
      if (wanted) polyfill(root);
    });
    return () => {
      wanted = false;
    };
  }, []);

  // A hidden panel stays findable: when find-in-page lands in one, the browser
  // shows it, and its tab has to follow.
  useEffect(() => {
    const root = rootRef.current;
    if (!root) return;
    const follow = (event: Event) => {
      const panel = (event.target as Element).closest<HTMLElement>("[role=tabpanel]");
      const language = panel?.dataset.language;
      if (isLanguage(language)) setSelected(language);
    };
    root.addEventListener("beforematch", follow);
    return () => root.removeEventListener("beforematch", follow);
  }, []);

  // React writes `hidden` as a plain boolean, which find-in-page cannot see into,
  // so the attribute is set here.
  useLayoutEffect(() => {
    const root = rootRef.current;
    if (!root) return;
    for (const panel of root.querySelectorAll<HTMLElement>("[role=tabpanel]")) {
      if (panel.dataset.language === selected) panel.removeAttribute("hidden");
      else panel.setAttribute("hidden", "until-found");
    }
    // Where the row of tabs has had to scroll, keep the chosen one in sight.
    // `container` keeps the page still; TypeScript's DOM types do not know it yet.
    const tabs = root.querySelector<HTMLElement>("[role=tablist]");
    if (tabs && tabs.scrollWidth > tabs.clientWidth) {
      const within = { block: "nearest", inline: "nearest", container: "nearest" };
      tabs.querySelector("[aria-selected=true]")?.scrollIntoView(within as ScrollIntoViewOptions);
    }
  }, [selected]);

  return (
    <div className="compare" ref={rootRef}>
      <div
        className="tabs"
        role="tablist"
        aria-label={`Code that ${what}, in ${languages.length} languages`}
        // Without `nomemory` the Tab key would return to the tab last focused, not the one chosen.
        {...{ focusgroup: "tablist nomemory" }}
      >
        {languages.map((language) => (
          <button
            key={language.id}
            type="button"
            role="tab"
            id={`${base}${language.id}`}
            aria-selected={language.id === selected}
            // Moving between tabs only moves focus: a press chooses, because panels differ in height.
            onClick={() => setSelected(language.id)}
            {...(language.id === selected ? { focusgroupstart: "" } : {})}
          >
            {language.name}
          </button>
        ))}
      </div>
      {languages.map((language) => (
        <div
          key={language.id}
          role="tabpanel"
          aria-labelledby={`${base}${language.id}`}
          data-language={language.id}
        >
          <Code
            lang={language.grammar}
            code={samples[id][language.id]}
            label={`${language.name} code that ${what}`}
            note={language.id === "squid" ? undefined : notes[language.id]}
            dense
          />
        </div>
      ))}
    </div>
  );
}
