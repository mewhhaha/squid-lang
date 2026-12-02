import { createHighlighter } from "@tanstack/highlight/core";
import { shell } from "@tanstack/highlight/languages/shell";
import { squid } from "./squid";

// Only the two languages the site shows, so no other grammar reaches the bundle.
export const highlighter = createHighlighter({ languages: [squid, shell] });
