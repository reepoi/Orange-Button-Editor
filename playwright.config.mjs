// Browser tests (e2e/): `npm run test:e2e` builds the app and serves the build.
import { defineConfig, devices } from "@playwright/test";

export default defineConfig({
  testDir: "e2e",
  testMatch: "*.spec.mjs",
  timeout: 60000,
  fullyParallel: true, // files in parallel, and their tests too, unless a file runs its steps in order (serial)
  reporter: [["list"]],
  use: {
    baseURL: "http://localhost:4173",
    ...devices["Desktop Chrome"],
    viewport: { width: 1400, height: 900 },
    screenshot: "only-on-failure",
  },
  webServer: {
    command: "npx vite preview --port 4173 --strictPort",
    url: "http://localhost:4173",
    reuseExistingServer: false,
    timeout: 30000,
  },
});
