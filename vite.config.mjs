import { defineConfig } from "vite";
import elm from "vite-plugin-elm";

export default defineConfig({
  plugins: [elm()],
  // sqlite-wasm loads its .wasm file next to its own module, which pre-bundling would break
  optimizeDeps: { exclude: ["@sqlite.org/sqlite-wasm"] },
});
