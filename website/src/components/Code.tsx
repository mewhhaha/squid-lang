import { useId, useMemo } from "react";
import { highlighter } from "../highlight/highlighter";

type CodeProps = {
  code: string;
  lang: "squid" | "shell";
  /** What the snippet is, for people who cannot see it. */
  label: string;
  /** Set smaller, for code quoted from a real file, whose lines run longer than a sample's. */
  dense?: boolean;
};

/** A sheet of paper with highlighted code on it and a button to copy it. */
export function Code({ code, lang, label, dense = false }: CodeProps) {
  const id = useId();
  const html = useMemo(() => highlighter.highlightToHtml(code.trimEnd(), { lang }), [code, lang]);

  return (
    <figure className={dense ? "sheet sheet-dense" : "sheet"}>
      <section
        className="sheet-scroll"
        id={id}
        aria-label={label}
        // oxlint-disable-next-line jsx-a11y/no-noninteractive-tabindex -- a scrolling region must take focus to be scrolled from the keyboard
        tabIndex={0}
        dangerouslySetInnerHTML={{ __html: html }}
      />
      <span className="copy">
        <button
          type="button"
          className="copy-button"
          aria-label={`Copy ${label}`}
          // Invoker commands: copy.ts listens for `--copy` and reads the target's text.
          {...{ command: "--copy", commandfor: id }}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path className="copy-icon" d="M9 9h10v11H9zM5 15V4h10" />
            <path className="copy-done" d="m5 13 4.5 4.5L19 7" />
          </svg>
        </button>
        <output className="copy-tip" />
      </span>
    </figure>
  );
}
