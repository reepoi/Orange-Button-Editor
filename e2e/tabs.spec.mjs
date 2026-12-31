// Tabs are independent: each loads its own file, whatever the others are doing, and shows its
// own progress and failure (design doc, Workspaces). GitHub is a fake whose answers a test can
// hold back, so a file stays loading for as long as the test needs.
import { test, expect } from "@playwright/test";
import fs from "node:fs";

// each test has a page of its own, and fails on any error in it
const errors = [];
test.beforeEach(({ page }) => { page.on("pageerror", e => errors.push(e.message)); });
test.afterEach(() => expect(errors.splice(0)).toEqual([]));

const bundled = fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8");
const small = name => `openapi: 3.2.1
info:
  version: '1'
  title: t
components:
  schemas:
    ${name}:
      description: ''
      type: object
      properties:
        Part:
          $ref: '#/components/schemas/Part'
      x-ob-usage-tips: ''
    Part:
      description: ''
      type: object
      allOf:
      - $ref: '#/components/schemas/PartItemType'
      x-ob-usage-tips: ''
    PartItemType:
      description: ''
      type: object
      properties:
        Value:
          type: string
      required:
      - Value
      x-ob-usage-tips: ''
`;

// Files by ref. answers[ref] is a list of functions, one per request, each giving
// {status, body} or a promise of it; the last one answers every request after.
async function gitHub(page, answers) {
  const asked = {};
  await page.route("https://api.github.com/**", async route => {
    const url = new URL(route.request().url());
    const headers = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*" };
    if (route.request().method() === "OPTIONS") return route.fulfill({ status: 204, headers });
    const branch = url.pathname.match(/\/branches\/(.+)$/);
    if (branch) return route.fulfill({ status: 200, headers, json: { name: branch[1], commit: { sha: `sha-${branch[1]}` } } });
    if (url.pathname.endsWith("/contents/Master-OB-OpenAPI.yaml")) {
      const ref = url.searchParams.get("ref").replace("sha-", "");
      const n = asked[ref] = (asked[ref] ?? 0) + 1;
      const { status, body } = await answers[ref][Math.min(n, answers[ref].length) - 1]();
      return route.fulfill({ status, headers, body });
    }
    return route.fulfill({ status: 404, headers, json: { message: "Not Found" } });
  });
  return asked;
}

const file = body => () => ({ status: 200, body });
function held(body) {
  let release;
  const wait = new Promise(r => { release = r; });
  return { answer: async () => { await wait; return { status: 200, body }; }, release: () => release() };
}

const tabs = page => page.locator("#workspace-tabs");
const tab = (page, title) => tabs(page).getByRole("link", { name: title });
const path = page => new URL(page.url()).pathname;

async function openRef(page, ref) {
  await page.getByRole("link", { name: "Orange Button Taxonomy Editor" }).click();
  await page.locator("#source-owner").fill("bob");
  await page.locator("#source-repo").fill("tax");
  await page.locator("#source-ref").fill(ref);
  await page.getByRole("button", { name: "Open", exact: true }).click();
  await page.waitForURL(`/gh/bob/tax/tree/${ref}`);
}

test("a file opens while another is still loading, which stays in its own tab when it is done", async ({ page }) => {
  const dev = held(small("FromDev"));
  await gitHub(page, { dev: [dev.answer] });
  await page.goto("/");
  await openRef(page, "dev");
  await expect(page.getByText("Importing bob/tax:dev…")).toBeVisible();
  await expect(tab(page, "bob/tax:dev …")).toHaveAttribute("aria-current", "page");

  // the bundled file does not wait for it
  await page.getByRole("link", { name: "Orange Button Taxonomy Editor" }).click();
  await page.getByRole("button", { name: "Open Master-OB-OpenAPI.yaml" }).click();
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  await expect(page.getByText("Importing", { exact: false })).toHaveCount(0);
  await expect(tab(page, "bob/tax:dev …")).toBeVisible();

  // and is not left when the other is done
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.waitForURL(/s=ACInput/);
  dev.release();
  await expect(tab(page, "bob/tax:dev …")).toHaveCount(0);
  await expect(tab(page, "bob/tax:dev")).toBeVisible();
  expect(path(page)).toBe("/bundled");
  await expect(page).toHaveURL(/s=ACInput/);

  await tab(page, "bob/tax:dev").click();
  await expect(page.locator("#schema-list").getByText("FromDev", { exact: true })).toBeVisible();
  await expect(page.locator("#schema-list").getByText("ACInput", { exact: true })).toHaveCount(0);
});

test("the start screen stays when a file finishes loading", async ({ page }) => {
  const dev = held(small("FromDev"));
  await gitHub(page, { dev: [dev.answer] });
  await page.goto("/gh/bob/tax/tree/dev");
  await page.getByText("Importing bob/tax:dev…").waitFor();
  await page.getByRole("link", { name: "Open a taxonomy" }).click();
  await page.locator("#source-owner").waitFor();
  dev.release();
  await expect(tab(page, "bob/tax:dev …")).toHaveCount(0);
  expect(path(page)).toBe("/");
  await expect(page.locator("#source-owner")).toBeVisible();
});

test("a failure is shown in its own tab, and Try again loads the file there", async ({ page }) => {
  const asked = await gitHub(page, {
    broken: [file("not: [a taxonomy"), file(small("Mended"))],
  });
  await page.goto("/bundled");
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  await openRef(page, "broken");
  await expect(page.getByRole("alert")).toContainText("Could not open bob/tax:broken: ");
  await expect(tab(page, "bob/tax:broken !")).toHaveAttribute("aria-current", "page");

  // the other tab knows nothing of it; coming back does not ask again
  await tab(page, "Master-OB-OpenAPI.yaml").click();
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  await expect(page.getByText("Could not open", { exact: false })).toHaveCount(0);
  await tab(page, "bob/tax:broken !").click();
  await expect(page.getByRole("alert")).toBeVisible();
  expect(asked.broken).toBe(1);

  await page.getByRole("button", { name: "Try again" }).click();
  await expect(page.locator("#schema-list").getByText("Mended", { exact: true })).toBeVisible();
  await expect(tab(page, "bob/tax:broken !")).toHaveCount(0);
  expect(asked.broken).toBe(2);
});

test("a tab closed while loading stays closed, and its late file is not taken for the next one", async ({ page }) => {
  const first = held(small("First"));
  const asked = await gitHub(page, { dev: [first.answer, file(small("Second"))] });
  await page.goto("/bundled");
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  await openRef(page, "dev");
  await expect.poll(() => asked.dev).toBe(1);
  await page.getByRole("button", { name: "Close bob/tax:dev" }).click();
  // the tab beside it is shown
  await page.waitForURL("/bundled");
  await expect(tab(page, "bob/tax:dev")).toHaveCount(0);

  await openRef(page, "dev");
  await expect(page.locator("#schema-list").getByText("Second", { exact: true })).toBeVisible();
  const late = page.waitForResponse(r => r.url().includes("/contents/"));
  first.release();
  await (await late).finished();
  await page.waitForTimeout(500); // for the bridge to have read it
  // asked of the database again, not only what was on screen
  await tab(page, "Master-OB-OpenAPI.yaml").click();
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).waitFor();
  await tab(page, "bob/tax:dev").click();
  await expect(page.locator("#schema-list").getByText("Second", { exact: true })).toBeVisible();
  await expect(page.locator("#schema-list").getByText("First", { exact: true })).toHaveCount(0);
});

test("a file from disk that cannot be read says so in its tab, and closing the only tab goes to the start screen", async ({ page }) => {
  await page.goto("/");
  const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByRole("button", { name: "Open a file…" }).click()]);
  await chooser.setFiles({ name: "bad.yaml", mimeType: "application/yaml", buffer: Buffer.from("not: [a taxonomy") });
  await expect(page.getByRole("alert")).toContainText("Could not open bad.yaml (local): ");
  expect(path(page)).toBe("/local/1");
  await expect(page.getByRole("button", { name: "Try again" })).toHaveCount(0);
  await page.getByRole("button", { name: "Close bad.yaml (local)" }).click();
  await page.waitForURL("/");
  await expect(tabs(page)).toHaveCount(0);
});

test("two links to the same loading file make one tab and one request", async ({ page }) => {
  const dev = held(bundled);
  const asked = await gitHub(page, { dev: [dev.answer] });
  await page.goto("/gh/bob/tax/tree/dev");
  await page.getByText("Importing bob/tax:dev…").waitFor();
  await openRef(page, "dev");
  await expect(tabs(page).getByRole("link", { name: /bob/ })).toHaveCount(1);
  dev.release();
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  expect(asked.dev).toBe(1);
});
