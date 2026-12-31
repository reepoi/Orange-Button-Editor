// The search box: filters as pills, completions, and the URL's text form.
// The steps run in order on one page, each building on the last, as a person would use the app.
import { test, expect } from "@playwright/test";

test.describe.configure({ mode: "serial" });

let page;
const errors = [];
const shot = n => page.screenshot({ path: test.info().outputPath(n + ".png") });
const wait = ms => page.waitForTimeout(ms);
let box;
const pills = () => page.getByRole("button", { name: /^Remove / }).evaluateAll(es => es.map(e => e.getAttribute("aria-label").slice(7)));
const value = async v => { for (let i = 0; i < 30; i++) { if (await box.inputValue() === v) return; await page.waitForTimeout(100); } throw new Error("input: " + JSON.stringify(await box.inputValue())); };
const focused = async () => { if (!(await box.evaluate(e => e === document.activeElement))) throw new Error("focus lost"); };

test.beforeAll(async ({ browser, baseURL }) => {
  const context = await browser.newContext({ baseURL, viewport: { width: 1400, height: 900 } });
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: baseURL });
  page = await context.newPage();
  page.setDefaultTimeout(6000);
  page.on("pageerror", e => errors.push(e.message));
  box = page.locator("#search");
  await page.goto("/bundled");
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
});

test.afterAll(async () => {
  await page?.context().close();
});

test("typing a filter and a space makes a pill; the URL keeps the text", async () => {
  await box.click();
  await box.pressSequentially("kind:element ");
  await page.getByRole("button", { name: "Remove kind:element" }).waitFor();
  await value(""); await focused();
  await page.waitForURL(/q=kind%3Aelement/);
});
test("free text stays text beside the pill", async () => {
  await box.pressSequentially("power");
  await page.waitForURL(/q=kind%3Aelement%20power/);
});
test("kind: offers every kind, any included, unless there is a kind pill already", async () => {
  await box.fill("");
  await box.pressSequentially("kind");
  const list = page.getByRole("listbox", { name: "Completions" });
  // the kind:element pill leaves no kind to offer
  await expect(list).toHaveCount(0);
  await page.getByRole("button", { name: "Remove kind:element" }).click();
  // the app gives the box its focus back; typed before that, the colon can land in front
  await expect(box).toBeFocused();
  await box.pressSequentially(":");
  await value("kind:");
  await list.getByText("kind:any", { exact: true }).waitFor();
  await list.getByText("every kind, item types included").waitFor();
  await list.getByText("kind:item_type", { exact: true }).waitFor();
  await page.keyboard.press("Escape");
  await box.fill("");
  await box.pressSequentially("kind:element ");
  await page.getByRole("button", { name: "Remove kind:element" }).waitFor();
});
test("key completions, chosen with the arrow keys and Enter", async () => {
  await box.fill("");
  await box.pressSequentially("con");
  const list = page.getByRole("listbox", { name: "Completions" });
  await list.getByText("contains:", { exact: true }).waitFor();
  await list.getByText("contains*:", { exact: true }).waitFor();
  await shot("s-keys");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("ArrowUp");
  await page.keyboard.press("Enter");
  await value("contains:");
});
test("name completions for contains:, chosen with Tab, become a pill", async () => {
  await box.pressSequentially("PowerA");
  const list = page.getByRole("listbox", { name: "Completions" });
  await list.getByRole("option").first().waitFor();
  await shot("s-names");
  await page.keyboard.press("Tab");
  await page.getByRole("button", { name: /^Remove contains:PowerA/ }).waitFor();
  await value(""); await focused();
  // the box is empty again, so it offers the filters instead of names
  await list.getByText("root", { exact: true }).waitFor();
  await expect(list.getByText("PowerAC", { exact: true })).toHaveCount(0);
  // but not the kinds of pills it has
  await expect(list.getByText("kind:", { exact: true })).toHaveCount(0);
  await expect(list.getByText("contains:", { exact: true })).toHaveCount(0);
  await list.getByText("contains*:", { exact: true }).waitFor();
  await expect.poll(pills).toEqual(["kind:element", "contains:PowerAC"]);
});
test("a completion can be clicked, and focus stays in the box", async () => {
  await box.pressSequentially("unu");
  await page.getByRole("option").getByText("unused").click();
  await page.getByRole("button", { name: "Remove unused" }).waitFor();
  await focused();
});
test("Escape closes the list", async () => {
  await box.pressSequentially("und");
  await page.getByRole("listbox").waitFor();
  await page.keyboard.press("Escape");
  await page.getByRole("listbox").waitFor({ state: "detached" });
  await box.fill("");
});
test("Backspace in the empty box takes back the last pill to edit", async () => {
  await box.press("Backspace");
  await page.getByRole("button", { name: "Remove unused" }).waitFor({ state: "detached" });
  await value("unused");
  // "unused" back to "un", then "undescribed"
  for (let i = 0; i < 4; i++) await box.press("Backspace");
  await box.pressSequentially("described ");
  await page.getByRole("button", { name: "Remove undescribed" }).waitFor();
});
test("removing a pill with its button", async () => {
  await page.getByRole("button", { name: "Remove kind:element" }).click();
  await expect.poll(pills).toEqual(["contains:PowerAC", "undescribed"]);
});
test("a URL query becomes pills, and drilling adds one", async () => {
  await page.goto("/bundled?q=kind%3Aobject%20device&s=Device");
  await page.getByRole("button", { name: "Remove kind:object" }).waitFor();
  await value("device");
  await page.getByText(/^Members/).waitFor();
  await page.getByText("AlternativeIdentifiers[]", { exact: true }).last().click();
  await page.getByRole("button", { name: "Remove in:Device" }).waitFor();
  await page.goBack();
  await page.getByRole("button", { name: "Remove kind:object" }).waitFor();
  await page.getByRole("button", { name: "Remove in:Device" }).waitFor({ state: "detached" });
  await shot("s-end");
});

test("the input follows the last pill, and a click in the box focuses it", async () => {
  await page.goto("/bundled?q=kind%3Aelement%20contains%3ADevice%20in%3AProject");
  box = page.locator("#search");
  const last = page.getByRole("button", { name: "Remove in:Project" });
  await last.waitFor();
  const pill = await last.boundingBox();
  const input = await box.boundingBox();
  // three short pills leave room on their line: the input is on it, after the last one
  expect(Math.abs(input.y + input.height / 2 - (pill.y + pill.height / 2))).toBeLessThan(pill.height);
  expect(input.x).toBeGreaterThan(pill.x);
  await page.getByText("contains:Device", { exact: true }).click();
  // the box focuses the input by a task, after the click
  await expect.poll(() => box.evaluate(e => e === document.activeElement)).toBe(true);
});

test("an empty box with the focus offers the filters, but not a pill it already has", async () => {
  await page.goto("/bundled?q=root");
  box = page.locator("#search");
  await page.getByRole("button", { name: "Remove root" }).waitFor();
  const list = page.getByRole("listbox", { name: "Completions" });
  await expect(list).toHaveCount(0);
  await box.click();
  await list.getByText("unused", { exact: true }).waitFor();
  await list.getByText("kind:", { exact: true }).waitFor();
  await expect(list.getByText("root", { exact: true })).toHaveCount(0);
  // typing narrows to completions as before; emptying the box brings the filters back
  await box.pressSequentially("Dev");
  await expect(list.getByText("unused", { exact: true })).toHaveCount(0);
  await box.fill("");
  await list.getByText("unused", { exact: true }).waitFor();
  await page.keyboard.press("Escape");
  await expect(list).toHaveCount(0);
});

test("an object in the list opens to its members, elements first, without selecting it", async () => {
  await page.goto("/bundled?q=kind%3Aobject%20BatterySystem");
  const list = page.locator("#schema-list");
  await list.getByText("BatterySystem{}", { exact: true }).waitFor();
  await list.getByTitle("Show its members").first().click();
  // its own members and those it inherits from System, elements, then objects, then arrays
  await list.getByText("CapacityDC", { exact: true }).waitFor();
  const lines = (await list.innerText()).split("\n").map(x => x.trim());
  const at = n => lines.indexOf(n);
  for (const n of ["CapacityDC", "CommissionDate", "SystemType", "BillOfMaterials{}", "SystemStage{}", "AlternativeIdentifiers[]"])
    expect(at(n), n).toBeGreaterThan(-1);
  expect(at("CommissionDate")).toBeGreaterThan(at("CapacityDC"));
  expect(at("BillOfMaterials{}")).toBeGreaterThan(at("SystemType"));
  expect(at("AlternativeIdentifiers[]")).toBeGreaterThan(at("SystemStage{}"));
  expect(page.url()).not.toMatch(/s=BatterySystem/);
  await list.getByTitle("Hide its members").first().click();
  await expect(list.getByText("CapacityDC", { exact: true })).toHaveCount(0);
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
