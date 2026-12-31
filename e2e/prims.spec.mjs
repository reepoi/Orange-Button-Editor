// Editing an item type's primitives, its enumeration constants and their per-constant constraints.
// The steps run in order on one page, each building on the last, as a person would use the app.
import { test, expect } from "@playwright/test";

test.describe.configure({ mode: "serial" });

let page;
const errors = [];
const shot = n => page.screenshot({ path: test.info().outputPath(n + ".png") });
const wait = ms => page.waitForTimeout(ms);


test.beforeAll(async ({ browser, baseURL }) => {
  const context = await browser.newContext({ baseURL, viewport: { width: 1400, height: 900 } });
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: baseURL });
  page = await context.newPage();
  page.setDefaultTimeout(6000);
  page.on("pageerror", e => errors.push(e.message));
  await page.goto("/bundled?s=Device");
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
});

test.afterAll(async () => {
  await page?.context().close();
});

test("create an item type with its first primitive; one with nothing is refused", async () => {
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByText("+ New schema").click();
  await page.getByRole("dialog").getByRole("radio", { name: "item type" }).click();
  await page.getByLabel("Name").fill("TestCodeItemType");
  await page.getByRole("button", { name: "Create" }).click();
  await page.getByText(/TestCodeItemType would declare no primitives and compose no item type/).waitFor();
  await page.locator("#new-primitive").getByRole("radio", { name: "Value" }).click();
  await shot("p-new");
  await page.getByRole("button", { name: "Create" }).click();
  await page.waitForURL(/s=TestCodeItemType/);
  await page.getByRole("heading", { name: "Own primitives 1", exact: true }).waitFor();
});
test("the last primitive of an item type that composes nothing stays", async () => {
  await page.getByText("Remove Value", { exact: true }).click();
  await page.getByText(/TestCodeItemType would declare no primitives/).waitFor();
  await page.getByRole("button", { name: "Dismiss" }).click();
});
test("declare Unit too", async () => {
  await page.getByRole("button", { name: "+ Unit" }).click();
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).waitFor();
  await page.getByText("No constants of its own yet.").waitFor();
});
test("make Value an array of unique integers, then a string again", async () => {
  await page.getByRole("radio", { name: "integer" }).first().click();
  await page.getByText("integer", { exact: true }).nth(0).waitFor();
  await page.getByRole("checkbox", { name: "Array" }).first().click();
  await page.getByRole("checkbox", { name: "Unique items" }).click();
  await page.getByText("array of integer, unique").waitFor();
  await page.getByRole("checkbox", { name: "Array" }).first().click();
  await page.getByRole("radio", { name: "string" }).first().click();
  await page.getByRole("checkbox", { name: "Unique items" }).waitFor({ state: "detached" });
});
test("an invalid pattern is refused with the reason", async () => {
  const f = page.getByLabel("Pattern of Value (empty for none)");
  await f.fill("^[0-9");
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).click();
  await page.getByText("not a valid regular expression").waitFor();
  await page.getByRole("button", { name: "Revert" }).click();
});
test("a refused draft stays with its schema, not the next one opened", async () => {
  const pattern = () => page.getByLabel("Pattern of Value (empty for none)");
  await pattern().fill("^[0-9");
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).click();
  await page.getByText("not a valid regular expression").waitFor();
  const open = async name => {
    // item types are listed only when the search asks for them
    await page.locator("#search").fill(`kind:item_type ${name}`);
    await page.locator("#schema-list").getByText(name, { exact: true }).click();
    await page.waitForURL(new RegExp(`s=${name}`));
  };
  await open("StringItemType");
  await page.getByRole("heading", { name: "Own primitives 1", exact: true }).waitFor();
  await expect(pattern()).toHaveValue("");
  await expect(page.getByText("not a valid regular expression")).toHaveCount(0);
  // and back: the draft was dropped, so the field shows what the schema has
  await open("TestCodeItemType");
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).waitFor();
  await expect(pattern()).toHaveValue("");
  await expect(page.getByText("not a valid regular expression")).toHaveCount(0);
  await page.locator("#search").fill("");
});

test("a valid pattern shows in the value summary", async () => {
  const f = page.getByLabel("Pattern of Value (empty for none)");
  const shown = page.getByText("^[A-Z0-9]+$", { exact: true });
  await f.fill("^[A-Z0-9]+$");
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).click();
  await shown.waitFor();
  await f.fill("");
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).click();
  await shown.waitFor({ state: "detached" });
});
test("add a Unit enumeration constant", async () => {
  await page.getByLabel("New Unit", { exact: true }).fill("Digits");
  await page.getByLabel("Title", { exact: true }).last().fill("Digits only");
  await page.getByRole("button", { name: "Add", exact: true }).last().click();
  await page.getByText("Digits", { exact: true }).waitFor();
});
test("constrain Value when Unit is Digits", async () => {
  await page.getByText("+ Validation").click();
  const form = page.getByLabel("New validation");
  await form.getByText('When Unit is Digits, require').waitFor();
  await form.getByRole("button", { name: "Add validation" }).click();
  await form.getByText("Enter a pattern, or choose date or date-time.").waitFor();
  await form.getByLabel("Pattern").fill("^[0-9]+$");
  await shot("p-form");
  await form.getByRole("button", { name: "Add validation" }).click();
  await page.getByText("Value matches ^[0-9]+$").waitFor();
  await form.waitFor({ state: "detached" });
});
test("Value with a pattern of its own can no longer be constrained per constant", async () => {
  await page.getByLabel("Pattern of Value (empty for none)").fill("^[0-9A-Z]+$");
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).click();
  await page.getByText(/would constrain Value both by a format or pattern and by enumeration constant .*; Value may have one or the other/).first().waitFor();
  await shot("p-refused");
  await page.getByRole("button", { name: "Revert" }).click();
});
test("remove the constraint, undo brings it back", async () => {
  await page.getByText("Value matches ^[0-9]+$").waitFor();
  await page.getByText("Remove", { exact: true }).nth(1).click();
  await page.getByText("Value matches ^[0-9]+$").waitFor({ state: "detached" });
  await page.getByRole("button", { name: /^Undo/ }).click();
  await page.getByText("Value matches ^[0-9]+$").waitFor();
});
test("removing a primitive removes its constants and their validation; one undo brings them back", async () => {
  await page.getByText("Remove Unit", { exact: true }).click();
  await page.getByRole("heading", { name: "Own primitives 1", exact: true }).waitFor();
  await expect(page.getByText("Digits", { exact: true })).toHaveCount(0);
  await page.getByRole("button", { name: /^Undo/ }).click();
  await page.getByRole("heading", { name: "Own primitives 2", exact: true }).waitFor();
  await page.getByText("Value matches ^[0-9]+$").waitFor();
});
test("the change log says it", async () => {
  await page.getByText(/^Changes \(\d+\)$/).click();
  await page.getByText("Change log").waitFor();
  expect(await page.locator("text=/^• /").allTextContents()).toEqual(["• Adds TestCodeItemType item type"]);
  await page.getByRole("button", { name: "Close", exact: true }).click();
});
test("example follows the constraint", async () => {
  await page.getByText("Example", { exact: true }).click();
  await page.getByText('"Digits"').first().waitFor();
  await shot("p-example");
});

test("StartTime is always a date-time: no other type or format is offered", async () => {
  await page.getByText("Details", { exact: true }).click();
  await page.getByRole("button", { name: "+ StartTime" }).click();
  await page.getByText("Always a date-time.").waitFor();
  const own = await page.getByRole("radio", { name: "integer" }).count();
  await page.getByText("Remove StartTime", { exact: true }).click();
  await page.getByText("Always a date-time.").waitFor({ state: "detached" });
  // the choices there are were the other primitives'
  await expect(page.getByRole("radio", { name: "integer" })).toHaveCount(own);
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
