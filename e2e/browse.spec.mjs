// Reading the taxonomy: opening it, searching, the tabs of a schema, drilling with
// breadcrumbs, paging, exporting, opening a local file and downloading a full example.
import { test, expect } from "@playwright/test";
import fs from "node:fs";

const source = new URL("../Master-OB-OpenAPI.yaml", import.meta.url);

test.describe.configure({ mode: "serial" });

let page;
const errors = [];
const count = () => page.getByText(/^[0-9,]+ schemas?$/).textContent();

test.beforeAll(async ({ browser, baseURL }) => {
  page = await browser.newPage({ baseURL, viewport: { width: 1400, height: 900 }, acceptDownloads: true });
  page.setDefaultTimeout(8000);
  page.on("pageerror", e => errors.push(e.message));
  page.on("console", m => { if (m.type() === "error") errors.push(m.text()); });
});

test.afterAll(async () => {
  await page?.context().close();
});

test("open the bundled file from the home page", async () => {
  await page.goto("/");
  await page.getByText("Open Master-OB-OpenAPI.yaml").click();
  await page.waitForURL(/\/bundled/);
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
});

test("search narrows the list and goes in the URL", async () => {
  await page.locator("#search").fill("kind:object Device");
  await page.waitForURL(/q=kind%3Aobject%20Device/);
  await expect(page.getByText(/^[0-9]+ schemas?$/)).not.toHaveText(/^9\d\d /);
});

test("typing keeps the list on screen until the new rows arrive", async () => {
  await page.locator("#search").fill("");
  await page.waitForURL(/q=kind%3Aobject(&|$)/);
  await page.getByText("Device", { exact: true }).first().waitFor();
  // the fewest rows the list ever shows while the search changes under it
  await page.evaluate(() => {
    const list = document.getElementById("schema-list");
    const rows = () => [...list.children].filter(c => c.textContent && c.textContent !== "Loading…").length;
    window.fewestRows = rows();
    new MutationObserver(() => (window.fewestRows = Math.min(window.fewestRows, rows())))
      .observe(list, { childList: true, subtree: true });
  });
  await page.locator("#search").pressSequentially("Dev", { delay: 30 });
  await page.waitForURL(/q=kind%3Aobject%20Dev/);
  await page.getByText(/^[0-9]+ schemas?$/).waitFor();
  expect(await page.evaluate(() => window.fewestRows)).toBeGreaterThan(0);
});

test("a schema's details, example and used-by tabs", async () => {
  await page.getByText("Device", { exact: true }).first().click();
  await page.getByText(/^Members \(/).waitFor();
  await page.getByText("Example", { exact: true }).click();
  await page.getByText("Shuffle").waitFor();
  await page.getByText("Used by", { exact: true }).click();
  await page.waitForURL(/tab=used/);
});

test("a URL names the schema, tab and seed, and the seed gives the same example", async () => {
  const shown = async () => {
    await page.goto("/bundled?q=in%3AProdID&s=ProdID&tab=example&seed=7");
    await page.getByText("Shuffle").waitFor();
    await expect(page.getByText("Generating…")).toHaveCount(0);
    return page.locator("body").innerText();
  };
  const first = await shown();
  expect(await shown()).toBe(first);
  // the seed stays in the URL, for those who look
  await expect(page.getByText(/Seed/)).toHaveCount(0);
});

test("Open level, after Download, opens one more level", async () => {
  await page.goto("/bundled?s=Portfolio&tab=example&seed=7");
  const buttons = page.getByRole("button", { name: /^(Shuffle|Copy|Download|Open level \d+)$/ });
  await page.getByRole("button", { name: "Open level 3" }).waitFor();
  expect(await buttons.allInnerTexts()).toEqual(["Shuffle", "Copy", "Download", "Open level 3"]);
  await page.getByRole("button", { name: "Open level 3" }).click();
  await page.getByRole("button", { name: "Open level 4" }).waitFor();
});

test("an item type's value card", async () => {
  await page.goto("/bundled?s=MassItemType");
  await page.getByText("Unit options", { exact: false }).first().waitFor();
});

test("drilling adds a breadcrumb, and Back removes it", async () => {
  await page.goto("/bundled?s=Device");
  await page.getByText(/^Members \(/).waitFor();
  await page.getByText("DeviceID", { exact: true }).click();
  await page.waitForURL(/s=DeviceID/);
  await page.getByText("Device ›").waitFor();
  await page.goBack();
  await page.waitForURL(u => !u.toString().includes("DeviceID"));
  await expect(page.getByText("Device ›")).toHaveCount(0);
});

test("scrolling loads every page of the list", async () => {
  await page.goto("/bundled");
  const total = parseInt((await count()).replace(/,/g, ""), 10);
  const list = page.locator(".s.sby").first();
  for (let i = 0; i < 30; i++) {
    await list.evaluate(e => (e.scrollTop = e.scrollHeight));
    await page.waitForTimeout(100);
    if ((await list.locator("> div").count()) >= total) break;
  }
  expect(await list.locator("> div").count()).toBe(total);
});

test("export gives back the file byte for byte", async () => {
  const [download] = await Promise.all([page.waitForEvent("download"), page.getByText("Export YAML").click()]);
  expect(download.suggestedFilename()).toBe("Master-OB-OpenAPI.yaml");
  expect(fs.readFileSync(await download.path(), "utf8")).toBe(fs.readFileSync(source, "utf8"));
});

test("open a local file into a second workspace", async () => {
  const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByText("Open a file…").click()]);
  await chooser.setFiles(source.pathname);
  await page.waitForURL(/\/local\/1/);
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  // a tab for each workspace
  await expect(page.getByRole("link", { name: /^Master-OB-OpenAPI\.yaml/ })).toHaveCount(2);
});

test("download a full example of Portfolio", async () => {
  await page.goto("/bundled?s=Portfolio&tab=example");
  await page.getByText("Download").waitFor();
  const [download] = await Promise.all([page.waitForEvent("download"), page.getByText("Download").click()]);
  const text = fs.readFileSync(await download.path(), "utf8");
  expect(text.length).toBeGreaterThan(100000);
  JSON.parse(text);
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
