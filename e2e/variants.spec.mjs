// How an array's items are chosen, and an object's variants: switching the relation in one
// edit, adding and removing, the loop the rules refuse, and the New schema dialog's choice.
import { test, expect } from "@playwright/test";

test.describe.configure({ mode: "serial" });

let page;
const errors = [];
const shot = n => page.screenshot({ path: test.info().outputPath(n + ".png") });

test.beforeAll(async ({ browser, baseURL }) => {
  page = await browser.newPage({ baseURL, viewport: { width: 1400, height: 900 } });
  page.setDefaultTimeout(6000);
  page.on("pageerror", e => errors.push(e.message));
});

test.afterAll(async () => {
  await page?.context().close();
});

const pick = async (link, name) => {
  await page.getByText(link, { exact: true }).click();
  await page.getByRole("textbox", { name: "Schema" }).fill(name);
  await page.locator("#picker-options").getByText(name, { exact: true }).click();
};

// The Remove beside a reference, found by its name on the same line
const removeBeside = name =>
  page.evaluate(n => {
    // the innermost elements with exactly this text, outside the schema list and the names of
    // an array member's items
    const leaf = t => [...document.querySelectorAll("body *")]
      .filter(d => !d.closest("#schema-list, .member-ref"))
      .filter(d => d.textContent === t && ![...d.children].some(c => c.textContent === t));
    const top = leaf(n)[0].getBoundingClientRect().top;
    leaf("Remove").find(d => Math.abs(d.getBoundingClientRect().top - top) < 6).click();
  }, name);

test("an array's items become any of several schemas", async () => {
  await page.goto("/bundled?s=Devices");
  await page.getByText("Array of", { exact: true }).waitFor();
  await page.getByRole("button", { name: "Edit" }).click();
  await expect(page.getByRole("radio", { name: "one schema" })).toBeChecked();
  await page.getByRole("radio", { name: "any of" }).click();
  await page.getByText("Array of any of").waitFor();
  await page.getByText("Undo (1)").waitFor();
  await pick("+ Add", "DeviceModule");
  await page.getByText("Undo (2)").waitFor();
  await pick("+ Add", "DeviceBattery");
  await page.getByText("Undo (3)").waitFor();
  await removeBeside("Device");
  await page.getByText("Undo (4)").waitFor();
  // with two, the first choice reads all of instead of one schema
  await expect(page.getByRole("radio", { name: "one schema" })).toHaveCount(0);
  await expect(page.getByRole("radio", { name: "all of" })).toHaveCount(1);
  await shot("v-items-any-of");

  await page.getByText("OpenAPI", { exact: true }).click();
  const definition = page.locator("#definition");
  await definition.getByText("anyOf:").waitFor();
  const text = await definition.innerText();
  // objects stay $refs, as the file writes them
  expect(text.split("\n").filter(l => /schemas\/Device/.test(l)).map(l => l.trim()))
    .toEqual(["- $ref: '#/components/schemas/DeviceBattery'", "- $ref: '#/components/schemas/DeviceModule'"]);

  // four undos and it is one schema, Device, again
  await page.getByText("Details", { exact: true }).click();
  for (let n = 4; n >= 1; n--) await page.getByText(`Undo (${n})`).click();
  await page.getByText("Redo (4)").waitFor();
  await expect(page.getByRole("radio", { name: "one schema" })).toBeChecked();
  await page.getByText("Array of", { exact: true }).waitFor();
});

test("an object gets variants, any of or one of", async () => {
  await page.goto("/bundled?s=Project");
  await page.getByRole("heading", { name: /^Members \d+$/ }).waitFor();
  // no variants: nothing to show while reading
  await expect(page.getByText(/^Variants/)).toHaveCount(0);
  await page.getByRole("button", { name: "Edit" }).click();
  await pick("+ Add a variant: any of", "Site");
  await page.getByText("Variants: any of").waitFor();
  await page.getByText("A value is also at least one of these objects").waitFor();
  await pick("+ Add a variant", "Location");
  await page.getByText("Undo (2)").waitFor();

  await page.getByText("Make it one of").click();
  await page.getByText("Variants: one of").waitFor();
  await page.getByText(/Warning: lists 2 objects under oneOf/).waitFor();
  await shot("v-object-one-of");
  await page.getByText("Make it any of").click();
  await page.getByText("Variants: any of").waitFor();
  await expect(page.getByText(/Warning: lists 2 objects under oneOf/)).toHaveCount(0);

  await page.getByText("OpenAPI", { exact: true }).click();
  await page.locator("#definition").getByText("anyOf:").waitFor();
  await page.getByText("Details", { exact: true }).click();
  await page.getByText("Variants: any of").waitFor();
  await removeBeside("Site");
  await page.getByText("Undo (5)").waitFor();
  await removeBeside("Location");
  await page.getByText("Add a variant: one of").waitFor();
});

test("a variant that leads back to the object is refused, and the picker says why", async () => {
  await page.goto("/bundled?s=Device");
  await page.getByRole("heading", { name: /^Members \d+$/ }).waitFor();
  await page.getByRole("button", { name: "Edit" }).click();
  await pick("+ Add a variant: one of", "DeviceModule");
  await page.getByText(/Device would be reached again from its variant DeviceModule/).waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
});

test("the New schema dialog makes an array of any of several", async () => {
  await page.getByText("+ New schema").click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("radio", { name: "array" }).click();
  await dialog.getByRole("radio", { name: "any of" }).click();
  await dialog.getByLabel("Name").fill("TestDevices");
  for (const n of ["DeviceModule", "DeviceBattery"]) {
    await dialog.getByRole("textbox", { name: "Find" }).fill(n);
    await page.locator("#new-options").getByText(n, { exact: true }).click();
  }
  // the text stays after a pick, marking the chosen; a second click takes it out
  await expect(dialog.getByRole("textbox", { name: "Find" })).toHaveValue("DeviceBattery");
  await page.locator("#new-options").getByText("✓ chosen").waitFor();
  await page.locator("#new-options").getByText("DeviceBattery", { exact: true }).click();
  await expect(dialog.getByText("×")).toHaveCount(1);
  await page.locator("#new-options").getByText("DeviceBattery", { exact: true }).click();
  await shot("v-new-chosen");
  // one schema is all of a list of one, so with two it reads all of, and keeps both
  await expect(dialog.getByRole("radio", { name: "one schema" })).toHaveCount(0);
  await dialog.getByRole("radio", { name: "all of" }).click();
  await expect(dialog.getByText("×")).toHaveCount(2);
  await dialog.getByRole("radio", { name: "any of" }).click();
  await dialog.getByRole("button", { name: "Create" }).click();
  await page.waitForURL(/s=TestDevices/);
  await page.getByText("Array of any of").waitFor();
  await page.getByText("DeviceBattery", { exact: true }).waitFor();
  await page.getByText("DeviceModule", { exact: true }).waitFor();
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
