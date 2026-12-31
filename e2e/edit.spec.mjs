// Editing: drafts applied on blur, undo and redo, references, rename, delete and new schemas.
// The steps run in order on one page, each building on the last, as a person would use the app.
import { test, expect } from "@playwright/test";
import fs from "node:fs";

test.describe.configure({ mode: "serial" });

let page;
const errors = [];
const shot = n => page.screenshot({ path: test.info().outputPath(n + ".png") });
const wait = ms => page.waitForTimeout(ms);


test.beforeAll(async ({ browser, baseURL }) => {
  page = await browser.newPage({ baseURL, viewport: { width: 1400, height: 900 }, acceptDownloads: true });
  page.setDefaultTimeout(6000);
  page.on("pageerror", e => errors.push(e.message));
  await page.goto("/bundled?s=Device");
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
});

test.afterAll(async () => {
  await page?.context().close();
});

test("Edit opens the Details tab", async () => {
  await page.getByText("Example", { exact: true }).click();
  await page.waitForURL(/tab=example/);
  await page.getByRole("button", { name: "Edit" }).click();
  await page.waitForURL(u => !u.toString().includes("tab="));
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
  await page.getByRole("button", { name: "Done" }).click();
});

test("edit description, applied on blur", async () => {
  await page.getByRole("button", { name: "Edit" }).click();
  const d = page.getByLabel("Description");
  await d.fill("A single device.");
  await page.getByRole("heading", { name: "Members 22", exact: true }).click();
  await page.getByText("Undo (1)").waitFor();
});
test("undo restores it", async () => {
  await page.getByText("Undo (1)").click();
  await page.getByText("Redo (1)").waitFor();
  const v = await page.getByLabel("Description").inputValue();
  if (!v.startsWith("A singular instance")) throw new Error("description is " + v);
});
test("add a member from the picker", async () => {
  await page.getByText("+ Add a member").click();
  await page.getByRole("textbox", { name: "Schema" }).fill("Mass");
  await page.getByText("Mass", { exact: true }).first().click();
  await page.getByRole("heading", { name: "Members 23", exact: true }).waitFor();
});
test("picker offers only allowed kinds", async () => {
  await page.getByText("+ Add a member").click();
  await page.getByRole("textbox", { name: "Schema" }).fill("ItemType");
  await wait(300);
  // each suggestion's kind is named in its tag's title
  const kinds = page.locator("#picker-options [title]");
  await kinds.first().waitFor();
  const n = await page.locator("#picker-options [title='item type']").count();
  await shot("e-picker");
  if (n > 0) throw new Error(n + " item types offered");
  await page.getByRole("button", { name: "Cancel" }).click();
});
// Scrolls a list of suggestions to its end, page by page, and gives its rows' texts
const scrollAll = async box => {
  let n = 0;
  for (let i = 0; i < 60; i++) {
    await box.evaluate(e => e.scrollTo(0, e.scrollHeight));
    await wait(120);
    const now = await box.locator("> div").count();
    if (now === n) break;
    n = now;
  }
  return box.locator("> div").allInnerTexts();
};

test("the picker and the new-schema dialog scroll through every option, a page at a time", async () => {
  await page.getByText("+ Add a member").click();
  const picker = page.locator("#picker-options");
  await picker.locator("> div").nth(49).waitFor();
  expect(await picker.locator("> div").count()).toBe(50);
  expect((await picker.boundingBox()).height).toBeLessThanOrEqual(281);
  const members = await scrollAll(picker);
  // every element, object and array but Device itself, each once
  expect(members.length).toBeGreaterThan(900);
  expect(new Set(members).size).toBe(members.length);
  // a text narrows them, those starting with it first
  await page.getByRole("textbox", { name: "Schema" }).fill("Device");
  await expect.poll(async () => (await picker.locator("> div").allInnerTexts()).length).toBeLessThan(50);
  const narrowed = (await picker.locator("> div").allInnerTexts()).map(t => t.split("\n").pop());
  const firstOther = narrowed.findIndex(n => !n.startsWith("Device"));
  expect(narrowed.slice(firstOther).every(n => !n.startsWith("Device"))).toBe(true);
  await page.getByRole("button", { name: "Cancel" }).click();

  await page.getByText("+ New schema").click();
  const options = page.locator("#new-options");
  await options.locator("> div").nth(49).waitFor();
  const itemTypes = await scrollAll(options);
  expect(itemTypes.length).toBeGreaterThan(100);
  expect(new Set(itemTypes).size).toBe(itemTypes.length);
  await page.getByRole("dialog").getByRole("button", { name: "Cancel" }).click();
});

test("remove the member", async () => {
  await page.locator(":text('Mass') >> xpath=ancestor::*[contains(@class,'r')][1]").first().waitFor();
  const rows = page.getByText("Remove");
  // the Remove beside Mass: members are sorted, so find the row by its name cell index
  const names = await page.locator("text=/^(AlternativeIdentifiers|Mass)$/").allTextContents();
  await page.evaluate(() => {
    const cells = [...document.querySelectorAll("#members-rows .member-ref")].filter(d => d.textContent === "Mass");
    const top = cells[0].getBoundingClientRect().top;
    const remove = [...document.querySelectorAll("div")].find(d => d.textContent === "Remove" && d.children.length === 0 && Math.abs(d.getBoundingClientRect().top - top) < 6);
    remove.click();
  });
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
});
test("rename rejects a bad name in the dialog", async () => {
  await page.getByRole("button", { name: "Rename…" }).click();
  await page.getByText(/schemas use Device/).waitFor();
  await shot("e-rename");
  await page.getByLabel("New name").fill("Dev ice");
  await page.getByRole("button", { name: "Rename", exact: true }).click();
  await page.getByText(/A name may use only/).waitFor();
});
test("rename goes through and follows the schema", async () => {
  await page.getByLabel("New name").fill("Gadget");
  await page.getByRole("button", { name: "Rename", exact: true }).click();
  await page.waitForURL(/s=Gadget/);
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
});
test("new element with two basic item types is refused", async () => {
  await page.getByText("+ New schema").click();
  await page.getByLabel("Name").fill("TestPower");
  await page.getByRole("textbox", { name: "Find" }).fill("NumberItemType");
  await page.getByRole("dialog").getByText("NumberItemType", { exact: true }).click();
  await page.getByRole("textbox", { name: "Find" }).fill("StringItemType");
  await page.getByRole("dialog").getByText("StringItemType", { exact: true }).click();
  await page.getByRole("button", { name: "Create" }).click();
  await page.getByText(/TestPower would compose 2 basic item types/).waitFor();
  await shot("e-new-refused");
});
test("new element is created and selected", async () => {
  await page.getByText("×").nth(1).click();
  await page.getByRole("textbox", { name: "Find" }).fill("PowerItemType");
  await page.getByRole("dialog").getByText("PowerItemType", { exact: true }).click();
  await page.getByRole("button", { name: "Create" }).click();
  await page.waitForURL(/s=TestPower/);
  await page.getByText("Unit enumeration").first().waitFor({ timeout: 3000 }).catch(() => {});
  await shot("e-new-element");
});
test("new item type declares an inherited unit, then narrows it by picking", async () => {
  await page.getByText("+ New schema").click();
  await page.getByRole("dialog").getByRole("radio", { name: "item type" }).click();
  await page.getByLabel("Name").fill("TestSmallPowerItemType");
  await page.getByRole("textbox", { name: "Find" }).fill("PowerItemType");
  await page.getByRole("dialog").getByText("PowerItemType", { exact: true }).click();
  await page.getByRole("button", { name: "Create" }).click();
  await page.waitForURL(/s=TestSmallPowerItemType/);
  // an inherited primitive is declared before its enumeration is narrowed
  await page.getByText("Declare Unit here to narrow its enumeration.").waitFor();
  await expect(page.getByText(/Add from PowerItemType/)).toHaveCount(0);
  await page.getByRole("button", { name: "+ Unit", exact: true }).click();
  await page.getByText(/Add from PowerItemType/).waitFor();
  await page.getByRole("button", { name: "+ kW", exact: true }).click();
  await page.getByText("kW", { exact: true }).waitFor();
  await page.getByRole("button", { name: "+ W", exact: true }).click();
  await page.getByText("W", { exact: true }).waitFor();
  await shot("e-enumeration");
});
test("the narrowed item type exports", async () => {
  const [dl] = await Promise.all([page.waitForEvent("download"), page.getByText("Export YAML", { exact: true }).click()]);
  const y = fs.readFileSync(await dl.path(), "utf8");
  const from = y.indexOf("\n    TestSmallPowerItemType:");
  const small = y.slice(from, from + 1 + y.slice(from + 1).search(/\n    [A-Za-z]/));
  expect(small.match(/const: .*/g)).toEqual(["const: W", "const: kW"]);
});
test("retitle an enumeration constant in place", async () => {
  const title = page.locator("input").filter({ hasNot: page.locator("xx") }).nth(3);
  const inputs = page.getByRole("textbox");
  const values = await inputs.evaluateAll(es => es.map(e => e.value));
  const i = values.indexOf("Kilowatt");
  if (i < 0) throw new Error("no Kilowatt title among " + JSON.stringify(values));
  await inputs.nth(i).fill("Kilowatt (kW)");
  await inputs.nth(i).press("Tab");
  await page.getByText(/Undo \(\d+\)/).waitFor();
  await wait(300);
  const after = await page.getByRole("textbox").evaluateAll(es => es.map(e => e.value));
  if (!after.includes("Kilowatt (kW)")) throw new Error("title not kept: " + JSON.stringify(after));
});
test("delete asks, then removes", async () => {
  await page.getByRole("button", { name: "Delete…" }).click();
  await page.getByText(/No schema uses TestSmallPowerItemType/).waitFor();
  await page.getByRole("button", { name: "Delete", exact: true }).click();
  await page.waitForURL(u => !u.toString().includes("s="));
});
test("deprecate a schema: marked in the header and the list, and found by the deprecated filter", async () => {
  await page.locator("#search").fill("Gadget");
  await page.locator("#schema-list").getByText("Gadget", { exact: true }).click();
  await page.getByText("Gadget", { exact: true }).nth(1).waitFor();
  if (await page.getByRole("button", { name: "Edit" }).isVisible()) await page.getByRole("button", { name: "Edit" }).click();
  await page.getByRole("checkbox", { name: "Deprecated" }).click();
  await page.getByText("deprecated", { exact: true }).waitFor();
  const name = page.locator("#schema-list").getByText("Gadget", { exact: true });
  // elm-ui puts the strike on an element around the text
  const struck = e => { for (let n = e; n; n = n.parentElement) if (getComputedStyle(n).textDecorationLine.includes("line-through")) return true; return false; };
  await expect.poll(() => name.evaluate(struck)).toBe(true);
  await page.locator("#search").fill("deprecated ");
  await page.getByText(/^1 schema$/).waitFor();
  await page.locator("#schema-list").getByText("Gadget", { exact: true }).waitFor();
  await page.getByRole("button", { name: "Remove deprecated" }).click();
});

test("export after edits", async () => {
  const [dl] = await Promise.all([page.waitForEvent("download"), page.getByText("Export YAML", { exact: true }).click()]);
  const y = fs.readFileSync(await dl.path(), "utf8");
  if (!y.includes("\n    Gadget:") || !y.includes("\n    TestPower:") || y.includes("TestSmallPowerItemType")) throw new Error("export lacks the edits");
  // only Gadget is deprecated, beside its description; no schema says deprecated: false
  const from = y.indexOf("\n    Gadget:");
  const gadget = y.slice(from, from + 1 + y.slice(from + 1).search(/\n    [A-Za-z]/));
  // metadata is at the top of every schema
  expect(gadget).toMatch(/\n      description: .*\n      deprecated: true\n/);
  expect(y.match(/deprecated: true/g)).toHaveLength(1);
  expect(y).not.toContain("deprecated: false");
});

test("a schema created again after its creation was undone is shown", async () => {
  const create = async () => {
    await page.getByText("+ New schema").click();
    await page.getByRole("dialog").getByRole("radio", { name: "object" }).click();
    await page.getByLabel("Name").fill("MadeTwice");
    await page.getByRole("button", { name: "Create" }).click();
    await page.getByRole("dialog").waitFor({ state: "detached" });
  };
  const missing = page.getByText(/There is no schema named/);
  await create();
  await page.waitForURL(/s=MadeTwice/);
  await page.getByRole("button", { name: /^Undo/ }).click();
  await missing.waitFor();
  await create();
  await missing.waitFor({ state: "detached" });
  await page.getByRole("button", { name: "Delete…" }).waitFor();
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
