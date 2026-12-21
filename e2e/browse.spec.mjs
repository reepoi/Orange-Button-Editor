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
  const context = await browser.newContext({ baseURL, viewport: { width: 1400, height: 900 }, acceptDownloads: true });
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: baseURL });
  page = await context.newPage();
  page.setDefaultTimeout(8000);
  page.on("pageerror", e => errors.push(e.message));
  page.on("console", m => { if (m.type() === "error") errors.push(m.text()); });
  // the start screen lists the taxonomy repository's open pull requests: none here, so the
  // test needs neither the network nor GitHub's 60-an-hour limit for unsigned requests
  await page.route("https://api.github.com/**", route => route.fulfill({ json: [] }));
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

test("before any edit the top bar has no Undo or Redo", async () => {
  await expect(page.getByRole("button", { name: /^(Undo|Redo)/ })).toHaveCount(0);
  await expect(page.getByText(/^(Undo|Redo)$/)).toHaveCount(0);
});

test("the overview counts schemas and warnings by kind, and each count is a search", async () => {
  await page.getByText("1,163 schemas, ").waitFor();
  await page.getByRole("heading", { name: "Schemas 1163", exact: true }).waitFor();
  // a rule that cannot apply to a kind shows a dash, not 0
  await page.getByText("Used by nothing", { exact: true }).waitFor();
  await expect(page.getByText("–", { exact: true })).toHaveCount(2);
  // arrays without a description: the No description row's array column
  await page.getByText("No description", { exact: true }).waitFor();
  await page.getByText("127", { exact: true }).click();
  await page.waitForURL(/q=undescribed%20kind%3Aarray/);
  await expect(page.getByText(/^[0-9,]+ schemas?$/)).toHaveText("127 schemas");
  await page.goBack();
  await expect(page.getByText(/^[0-9,]+ schemas?$/)).toHaveText("934 schemas");
  await expect(page.locator("#search")).toHaveValue("");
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
  await page.getByRole("heading", { name: /^Members \d+$/ }).waitFor();
  await page.getByText("Example", { exact: true }).click();
  await page.getByText("Regenerate").waitFor();
  await page.getByText("Used by", { exact: true }).click();
  await page.waitForURL(/tab=used/);
});

test("a URL names the schema, tab and seed, and the seed gives the same example", async () => {
  const shown = async () => {
    await page.goto("/bundled?q=in%3AProdID&s=ProdID&tab=example&seed=7");
    await page.getByText("Regenerate").waitFor();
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
  const buttons = page.getByRole("button", { name: /^(Regenerate|Download|Open one more level)$/ });
  const more = page.getByRole("button", { name: "Open one more level" });
  await expect(more).toHaveAttribute("title", "Opens level 3");
  expect(await buttons.allInnerTexts()).toEqual(["Download", "Regenerate", "Open one more level"]);
  await more.click();
  await expect(more).toHaveAttribute("title", "Opens level 4");
});

test("the OpenAPI tab shows the schema as the file writes it, with the elements it uses resolved", async () => {
  await page.goto("/bundled?s=Address");
  await page.getByText("OpenAPI", { exact: true }).click();
  await page.waitForURL(/tab=openapi/);
  const yaml = page.locator("#definition");
  await yaml.getByText("AddrLine1:").waitFor();
  const lines = () => yaml.evaluate(e => [...e.children].map(l => l.textContent));
  let text = await lines();
  // the schema's name is the top-level key, as in components.schemas, then the compact form
  expect(text.slice(0, 7)).toEqual(["Address:", "description: Physical or Mailing address", "type: object",
    "properties:", "AddrLine1:", "description: First line of a mailing or physical address.", "type: object"]);
  expect(text).toContain("Value:  # from StringItemType");
  // highlighted: keywords, schema names and primitives as keys, strings, comments; lines keep their indent
  const colour = async (line, words) =>
    yaml.locator("> div").nth(line).locator("span", { hasText: words }).first()
      .evaluate(e => getComputedStyle(e).color);
  expect(await colour(0, /^Address$/)).toBe("rgb(21, 101, 192)");
  expect(await colour(2, /^type$/)).toBe("rgb(17, 99, 41)");
  expect(await colour(2, /^object$/)).toBe("rgb(10, 48, 105)");
  expect(await yaml.locator("> div").nth(4).evaluate(e => e.style.paddingLeft)).toBe("8ch");
  const member = yaml.locator("> div", { hasText: /^AddrLine1:/ });
  expect(await member.locator("span").first().evaluate(e => getComputedStyle(e).color)).toBe("rgb(21, 101, 192)");
  const value = yaml.locator("> div", { hasText: /^Value:  # from StringItemType/ }).first();
  expect(await value.locator("span").first().evaluate(e => getComputedStyle(e).color)).toBe("rgb(120, 60, 0)");
  expect(await value.locator(".comment").evaluate(e => getComputedStyle(e).color)).toBe("rgb(110, 119, 129)");
  // no choice of form: the tab shows the file's own
  expect(await page.getByRole("radio").count()).toBe(0);
  // Download gives the same text, with the comments
  const [download] = await Promise.all([page.waitForEvent("download"), page.getByText("Download").click()]);
  expect(download.suggestedFilename()).toBe("Address-openapi.yaml");
  const whole = fs.readFileSync(await download.path(), "utf8");
  expect(whole).toMatch(/^Address:\n  description: Physical or Mailing address\n  type: object\n  properties:\n/);
  expect(whole).toContain("# from StringItemType");
});

test("in the OpenAPI tab a $ref goes to its schema, and a member's key drills into it", async () => {
  await page.goto("/bundled?s=DeviceBattery&tab=openapi");
  const yaml = page.locator("#definition");
  const lines = () => yaml.evaluate(e => [...e.children].map(l => l.textContent));
  await yaml.getByText("Firmware:").waitFor();
  // the parent stays a $ref, and goes to Device
  await yaml.locator(".link", { hasText: "'#/components/schemas/Device'" }).click();
  await page.waitForURL(/s=Device(&|$)/);
  expect(page.url()).toContain("tab=openapi");
  await expect.poll(async () => (await lines()).slice(0, 3)).toEqual(
    ["Device:", "description: A singular instance of a Product, usually with a serial number or other unique identifier.",
     "type: object"]);
  // a member's key drills into it, as a member of its object, and the tab stays open
  await yaml.locator(".link", { hasText: /^DeviceID$/ }).click();
  await page.waitForURL(/s=DeviceID/);
  expect(page.url()).toContain("q=in%3ADevice");
  expect(page.url()).toContain("tab=openapi");
  await expect.poll(async () => (await lines()).slice(0, 3)).toEqual(
    ["DeviceID:", "description: The identifier of an individual piece of equipment", "type: object"]);
});

test("code sits in a box that scrolls inside itself, with a copy button that stays in its corner", async () => {
  for (const [schema, tab, box, start] of [["Device", "openapi", "#definition-box", "Device:\n  description: "],
                                           ["Devices", "example", "#example-box", "[\n  {\n"]]) {
    await page.goto(`/bundled?s=${schema}&tab=${tab}&seed=3`);
    const scroller = page.locator(box);
    await scroller.locator("text=/Device|items/").first().waitFor();
    const size = await scroller.evaluate(e => ({ scroll: e.scrollHeight, client: e.clientHeight }));
    expect(size.scroll).toBeGreaterThan(size.client);
    // the box ends above the workspace tabs at the bottom of the window, which cover nothing
    const bottom = await scroller.boundingBox();
    const bar = await page.locator("#workspace-tabs").boundingBox();
    expect(bottom.y + bottom.height).toBeLessThanOrEqual(bar.y);
    expect(bar.y + bar.height).toBeLessThanOrEqual(page.viewportSize().height + 1);
    const copy = page.getByRole("button", { name: "Copy" });
    const before = await copy.boundingBox();
    await scroller.evaluate(e => e.scrollTo(0, 2000));
    expect(await scroller.evaluate(e => e.scrollTop)).toBeGreaterThan(0);
    expect(await copy.boundingBox()).toEqual(before);
    await copy.click();
    await page.getByText(/^Copied the (whole example|definition)/).waitFor();
    const copied = await page.evaluate(() => navigator.clipboard.readText());
    expect(copied.startsWith(start)).toBe(true);
  }
});

test("in the Example tab a click on a closed node opens only that one", async () => {
  await page.goto("/bundled?s=Devices&tab=example&seed=7");
  const closed = page.locator("#example-box").getByText(/^\{ … \w+ \}$/);
  await closed.first().waitFor();
  const before = await closed.allInnerTexts();
  expect(before.length).toBeGreaterThan(1);
  await closed.first().click();
  // the first is open now, the others are still closed, and the level is unchanged
  await expect.poll(() => closed.allInnerTexts()).not.toContain(before[0]);
  const after = await closed.allInnerTexts();
  for (const other of before.slice(1)) expect(after).toContain(other);
  await expect(page.getByRole("button", { name: "Open one more level" })).toHaveAttribute("title", "Opens level 3");
});

test("an item type's value card", async () => {
  await page.goto("/bundled?s=MassItemType");
  await page.getByText("Unit enumeration", { exact: false }).first().waitFor();
});

test("drilling adds a breadcrumb, and Back removes it", async () => {
  await page.goto("/bundled?s=Device");
  await page.getByRole("heading", { name: /^Members \d+$/ }).waitFor();
  await page.getByText("DeviceID", { exact: true }).click();
  await page.waitForURL(/s=DeviceID/);
  await page.getByText("Device ›").waitFor();
  await page.goBack();
  await page.waitForURL(u => !u.toString().includes("DeviceID"));
  await expect(page.getByText("Device ›")).toHaveCount(0);
});

test("an array member's item names open the item, as the member's name opens the member", async () => {
  await page.goto("/bundled?s=Device");
  await page.getByRole("heading", { name: /^Members \d+$/ }).waitFor();
  await page.locator(".member-ref", { hasText: /^Comment$/ }).click();
  await page.waitForURL(/s=Comment\b/);
  await page.getByText("Device ›").waitFor();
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
  const [download] = await Promise.all([page.waitForEvent("download"), page.getByText("Export YAML", { exact: true }).click()]);
  expect(download.suggestedFilename()).toBe("Master-OB-OpenAPI.yaml");
  expect(fs.readFileSync(await download.path(), "utf8")).toBe(fs.readFileSync(source, "utf8"));
});

test("the export menu also offers the core form, with one shape per kind", async () => {
  await page.getByRole("button", { name: "Export options" }).click();
  await page.locator("#export-menu").getByText("Compact YAML").waitFor();
  const [download] = await Promise.all([page.waitForEvent("download"),
    page.locator("#export-menu").getByText("Core form YAML").click()]);
  expect(download.suggestedFilename()).toBe("Master-OB-OpenAPI.core.yaml");
  await expect(page.locator("#export-menu")).toHaveCount(0);
  const core = fs.readFileSync(await download.path(), "utf8");
  // an array keeps its allOf part, and one item schema is a list of one
  expect(core).toContain("    ACOutputs:\n      description: ''\n      allOf:\n      - type: array\n        items:\n          allOf:\n          - $ref: '#/components/schemas/ACOutput'\n");
  expect(core.length).toBeGreaterThan(fs.readFileSync(source, "utf8").length);
});

test("open a local file into a second workspace", async () => {
  // the + after the tabs goes to the start screen, which opens a file
  await page.locator("#workspace-tabs").getByRole("link", { name: "Open a taxonomy" }).click();
  await page.waitForURL(u => u.pathname === "/");
  const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByRole("button", { name: "Open a file…" }).click()]);
  await chooser.setFiles(source.pathname);
  await page.waitForURL(/\/local\/1/);
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  // a tab for each workspace, along the bottom of the window, the open one marked
  const tabs = page.locator("#workspace-tabs").getByRole("link", { name: /^Master-OB-OpenAPI\.yaml/ });
  await expect(tabs).toHaveCount(2);
  await expect(tabs.nth(1)).toHaveAttribute("aria-current", "page");
  const bar = await page.locator("#workspace-tabs").boundingBox();
  expect(bar.y + bar.height).toBeGreaterThan(page.viewportSize().height - 2);
  // the other tab goes back to the bundled workspace
  await tabs.nth(0).click();
  await page.waitForURL(/\/bundled/);
  await expect(tabs.nth(0)).toHaveAttribute("aria-current", "page");
});

test("a workspace tab closes; one with changes asks first", async () => {
  const bar = page.locator("#workspace-tabs");
  const tabs = bar.getByRole("link", { name: /^Master-OB-OpenAPI\.yaml/ });
  // change the local workspace, so its tab shows a dot
  await tabs.nth(1).click();
  await page.waitForURL(/\/local\/1/);
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("Changed here.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByText("Undo (1)").waitFor();
  await expect(tabs.nth(1)).toHaveText(/●$/);
  await page.getByRole("button", { name: "Done" }).click();
  // closing it asks, and Cancel keeps it
  await bar.getByRole("button", { name: "Close Master-OB-OpenAPI.yaml (local)" }).click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText("Its 1 change is only in this browser tab");
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await expect(tabs).toHaveCount(2);
  // Close drops it, and the tab before it opens
  await bar.getByRole("button", { name: "Close Master-OB-OpenAPI.yaml (local)" }).click();
  await dialog.getByRole("button", { name: "Close", exact: true }).click();
  await page.waitForURL(/\/bundled/);
  await expect(tabs).toHaveCount(1);
  await expect(tabs.nth(0)).toHaveAttribute("aria-current", "page");
  // a workspace without changes closes at once; the last one closed goes home, and the bar goes
  await bar.getByRole("button", { name: "Close Master-OB-OpenAPI.yaml" }).click();
  await page.waitForURL(u => u.pathname === "/");
  await expect(bar).toHaveCount(0);
  await page.getByText("Open Master-OB-OpenAPI.yaml").waitFor();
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
