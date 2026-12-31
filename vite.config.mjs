import fs from "node:fs";
import { defineConfig } from "vite";
import elm from "vite-plugin-elm";

// The deployed site's policy (infra/), sent here too so that the browser tests run under it
const csp = fs.readFileSync(new URL("infra/modules/site/csp.txt", import.meta.url), "utf8").trim();

export default defineConfig({
  plugins: [elm()],
  // sqlite-wasm loads its .wasm file next to its own module, which pre-bundling would break
  optimizeDeps: { exclude: ["@sqlite.org/sqlite-wasm"] },
  preview: { headers: { "Content-Security-Policy": csp } },
});
