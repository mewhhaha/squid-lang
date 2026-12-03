/** The parts of planets.sq the home page quotes. Made by the `planetsExcerpts` plugin in vite.config.ts. */
declare module "virtual:planets-excerpts" {
  const excerpts: Record<"dice" | "kinds" | "owner" | "spark", string>;
  export default excerpts;
}

/** The tour's code by section and language. Made by the `tourSamples` plugin in vite.config.ts. */
declare module "virtual:tour-samples" {
  const samples: Record<
    import("./content/tour").TourId,
    Record<import("./content/tour").LanguageId, string>
  >;
  export default samples;
}
