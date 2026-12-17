/** The sections of the tour, in page order. Each has one sample per language in `samples/tour`. */
export const tourIds = [
  "owned",
  "fork",
  "packed",
  "streams",
  "lengths",
  "bitfield",
  "patterns",
  "effects",
  "comptime",
  "operators",
  "spark",
] as const;

export type TourId = (typeof tourIds)[number];

/**
 * The languages a sample is shown in, Squid first. `ext` is the sample's file
 * extension, and `grammar` the highlighter's name for the language.
 */
export const languages = [
  { id: "squid", name: "Squid", ext: "sq", grammar: "squid" },
  { id: "rust", name: "Rust", ext: "rs", grammar: "rust" },
  { id: "haskell", name: "Haskell", ext: "hs", grammar: "haskell" },
  { id: "typescript", name: "TypeScript", ext: "ts", grammar: "ts" },
] as const;

export type LanguageId = (typeof languages)[number]["id"];
