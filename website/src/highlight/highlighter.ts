import { createHighlighter } from "@tanstack/highlight/core";
import { rust } from "@tanstack/highlight/languages/rust";
import { shell } from "@tanstack/highlight/languages/shell";
import { ts } from "@tanstack/highlight/languages/ts";
import { haskell } from "./haskell";
import { labelled } from "./labelled";
import { squid } from "./squid";

// Only the languages the site shows, so no other grammar reaches the bundle.
export const highlighter = createHighlighter({
  languages: [
    squid,
    shell,
    // Rust's attributes and macro variables are compile-time things: the theme's `meta`.
    labelled(rust, { attr: "meta", variable: "meta" }),
    haskell,
    labelled(ts),
  ],
});

/** A language the highlighter knows. */
export type CodeLanguage = "squid" | "shell" | "rust" | "haskell" | "ts";
