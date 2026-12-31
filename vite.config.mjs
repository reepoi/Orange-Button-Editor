import fs from "node:fs";
import { defineConfig } from "vite";
import elm from "vite-plugin-elm";

// The deployed site's policy (infra/), sent here too so that the browser tests run under it
const infra = path => fs.readFileSync(new URL(`infra/${path}`, import.meta.url), "utf8");
const csp = infra("modules/site/csp.txt").trim();

// SITE names the site being built, a folder of infra/, whose OAuth app the editor signs in with
const { SITE } = process.env;
const clientId = SITE && JSON.parse(infra(`${SITE}/terraform.tfvars.json`)).github_client_id;

export default defineConfig({
  plugins: [elm()],
  define: SITE ? { "import.meta.env.VITE_GITHUB_CLIENT_ID": JSON.stringify(clientId) } : {},
  // sqlite-wasm loads its .wasm file next to its own module, which pre-bundling would break
  optimizeDeps: { exclude: ["@sqlite.org/sqlite-wasm"] },
  preview: { headers: { "Content-Security-Policy": csp } },
});
