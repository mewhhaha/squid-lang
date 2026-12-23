import { readFileSync } from "node:fs";
import { copyFile, mkdir } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { tanstackRouter } from "@tanstack/router-plugin/vite";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vite";
import { languages, tourIds } from "./src/content/tour.ts";
import { cuts as gameCuts } from "./src/games/excerpts.ts";
import { cuts, excerpt } from "./src/planets/excerpts.ts";

// GitHub Pages serves the project site from /<repo>/.
const base = process.env.BASE_PATH ?? "/squid-lang/";

// Routes that should answer with a real 200 on a static host.
const staticRoutes = ["tour", "examples"];

/** Preload the one variable font file every page needs for its first paint. */
function preloadFont(): Plugin {
  return {
    name: "squid:preload-font",
    transformIndexHtml: {
      order: "post",
      handler(_html, context) {
        const file = Object.keys(context.bundle ?? {}).find((name) =>
          /recursive-latin-full-normal.*\.woff2$/.test(name),
        );
        if (!file) return [];
        return [
          {
            tag: "link",
            attrs: {
              rel: "preload",
              as: "font",
              type: "font/woff2",
              href: base + file,
              crossorigin: "",
            },
            injectTo: "head",
          },
        ];
      },
    },
  };
}

/** A static host has no router: give each route, and the 404, a copy of the shell. */
function staticShells(): Plugin {
  let outDir = "dist";
  return {
    name: "squid:static-shells",
    apply: "build",
    configResolved(config) {
      outDir = config.build.outDir;
    },
    async closeBundle() {
      const shell = join(outDir, "index.html");
      const copyTo = async (...path: string[]) => {
        await mkdir(join(outDir, ...path.slice(0, -1)), { recursive: true });
        await copyFile(shell, join(outDir, ...path));
      };
      await Promise.all([
        copyTo("404.html"),
        ...staticRoutes.map((route) => copyTo(route, "index.html")),
      ]);
    },
  };
}

/**
 * The parts of planets.sq the home page quotes, cut out when the site is built.
 * The page ships only the lines it shows, and a cut that no longer lands fails the build.
 */
function planetsExcerpts(): Plugin {
  const id = "virtual:planets-excerpts";
  const file = fileURLToPath(new URL("./src/planets/planets.sq", import.meta.url));
  return {
    name: "squid:planets-excerpts",
    resolveId: (source) => (source === id ? `\0${id}` : undefined),
    load(resolved) {
      if (resolved !== `\0${id}`) return undefined;
      this.addWatchFile(file);
      const source = readFileSync(file, "utf8");
      const quoted = Object.entries(cuts).map(([name, runs]) => [name, excerpt(source, runs)]);
      return `export default ${JSON.stringify(Object.fromEntries(quoted))};`;
    },
  };
}

/** The parts of the games the site quotes, cut out the same way. */
function gamesExcerpts(): Plugin {
  const id = "virtual:games-excerpts";
  const folder = fileURLToPath(new URL("./src/games/", import.meta.url));
  return {
    name: "squid:games-excerpts",
    resolveId: (source) => (source === id ? `\0${id}` : undefined),
    load(resolved) {
      if (resolved !== `\0${id}`) return undefined;
      const quoted = Object.entries(gameCuts).map(([name, { file, runs }]) => {
        this.addWatchFile(join(folder, file));
        return [name, excerpt(readFileSync(join(folder, file), "utf8"), runs, file)];
      });
      return `export default ${JSON.stringify(Object.fromEntries(quoted))};`;
    },
  };
}

/**
 * The tour's code, one file per section and language, read from samples/tour
 * when the site is built. A section without all of its files fails the build.
 */
function tourSamples(): Plugin {
  const module = "virtual:tour-samples";
  const folder = fileURLToPath(new URL("./samples/tour/", import.meta.url));
  return {
    name: "squid:tour-samples",
    resolveId: (source) => (source === module ? `\0${module}` : undefined),
    load(resolved) {
      if (resolved !== `\0${module}`) return undefined;
      const read = (name: string) => {
        this.addWatchFile(join(folder, name));
        return readFileSync(join(folder, name), "utf8");
      };
      const samples = tourIds.map((tour) => [
        tour,
        Object.fromEntries(languages.map(({ id, ext }) => [id, read(`${tour}.${ext}`)])),
      ]);
      return `export default ${JSON.stringify(Object.fromEntries(samples))};`;
    },
  };
}

export default defineConfig({
  base,
  // three.js is the one large chunk, and it loads after first paint, only for the mascot.
  build: { chunkSizeWarningLimit: 700 },
  plugins: [
    tanstackRouter({ target: "react", autoCodeSplitting: true }),
    react(),
    preloadFont(),
    planetsExcerpts(),
    gamesExcerpts(),
    tourSamples(),
    staticShells(),
  ],
});
