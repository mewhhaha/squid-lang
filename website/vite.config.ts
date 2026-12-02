import { copyFile, mkdir } from "node:fs/promises";
import { join } from "node:path";
import { tanstackRouter } from "@tanstack/router-plugin/vite";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vite";

// GitHub Pages serves the project site from /<repo>/.
const base = process.env.BASE_PATH ?? "/squid-lang/";

// Routes that should answer with a real 200 on a static host.
const staticRoutes = ["tour"];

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

export default defineConfig({
  base,
  // three.js is the one large chunk, and it loads after first paint, only for the mascot.
  build: { chunkSizeWarningLimit: 700 },
  plugins: [
    tanstackRouter({ target: "react", autoCodeSplitting: true }),
    react(),
    preloadFont(),
    staticShells(),
  ],
});
