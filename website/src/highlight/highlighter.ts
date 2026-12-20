import { createHighlighter } from "@tanstack/highlight/core";
import { shell } from "@tanstack/highlight/languages/shell";
import { ts } from "@tanstack/highlight/languages/ts";
import { haskell } from "./haskell";
import { labelled } from "./labelled";
import { squid } from "./squid";

// Only the languages the site shows, so no other grammar reaches the bundle.
export const highlighter = createHighlighter({
  languages: [squid, shell, haskell, labelled(ts)],
});

/** A language the highlighter knows. */
export type CodeLanguage = "squid" | "shell" | "haskell" | "ts";
