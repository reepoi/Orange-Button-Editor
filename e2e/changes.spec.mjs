// The Changes view: the diff against the opened file, the change log, taking edits back.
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

test("no changes at first: the bar offers only Compare", () => page.getByText("Compare…").waitFor());
test("make changes", async () => {
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("A single device.");
  await page.getByRole("heading", { name: "Members 22", exact: true }).click();
  await page.getByText("Changes (1)").waitFor();
  await page.getByText("+ New schema").click();
  await page.getByLabel("Name").fill("TestPower");
  await page.getByRole("textbox", { name: "Find" }).fill("PowerItemType");
  await page.getByRole("dialog").getByText("PowerItemType", { exact: true }).click();
  await page.getByRole("textbox", { name: "Find" }).fill("NumberItemType");
  await page.getByRole("dialog").getByText("NumberItemType", { exact: true }).click();
  await page.getByRole("button", { name: "Create" }).click();
  await page.waitForURL(/s=TestPower/);
  await page.getByText("Changes (4)").waitFor();
  // back to Device, in the app, and give it the new element as a member
  await page.goBack();
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
  await page.getByText("+ Add a member").click();
  await page.getByRole("textbox", { name: "Schema" }).fill("TestPower");
  await page.getByText("TestPower", { exact: true }).last().click();
  await page.getByRole("heading", { name: "Members 23", exact: true }).waitFor();
  await page.getByText("Changes (5)").waitFor();
});
test("the problems filter runs", async () => {
  await page.locator("#search").fill("problems");
  await page.getByText(/^[0-9]+ schemas?$/).waitFor();
});
test("changed schemas are marked, and the changed filter lists them", async () => {
  await page.locator("#search").fill("changed");
  await page.getByText("2 schemas").waitFor();
  const names = await page.locator("text=/^(Device|TestPower)$/").count();
  if (names < 2) throw new Error("listed " + names);
  if (await page.getByTitle("changed").count() < 2) throw new Error("markers missing");
});
test("the changes view shows the log and the edits", async () => {
  await page.getByText("Changes (5)").click();
  await page.waitForURL(/view=changes/);
  await page.getByRole("heading", { name: "Edits 5", exact: true }).waitFor();
  await page.getByText("Change log").waitFor();
  await shot("c-changes");
  expect(await page.locator("text=/^• /").allTextContents()).toEqual(["• Adds TestPower element", "• Device: adds member TestPower", "• Updates the description of Device"]);
});
test("copy the change log as Markdown", async () => {
  await page.getByRole("button", { name: "Copy as Markdown" }).click();
  await page.getByText("Copied").waitFor().catch(() => {});
  const text = await page.evaluate(() => navigator.clipboard.readText());
  expect(text).toBe("- Adds TestPower element\n- Device: adds member TestPower\n- Updates the description of Device");
});
test("the edits fold under the log until asked for", async () => {
  await page.locator("text=/^Create the element TestPower/").waitFor({ state: "detached" });
  await page.getByText("Show, to take one back").click();
});
test("taking back the create takes back the member that needs it", async () => {
  const row = page.locator("text=/^Create the element TestPower/");
  await row.waitFor();
  const rows = page.getByText("Take back", { exact: true });
  const texts = await page.locator("text=/^(Create the|Add |Describe |Rename |Remove |Delete )/").allTextContents();
  const i = texts.findIndex(t => t.startsWith("Create the"));
  await rows.nth(i).click();
  await page.getByText(/Take back the 4 highlighted edits/).waitFor();
  await shot("c-confirm");
  await page.getByRole("button", { name: "Take back", exact: true }).click();
  await page.getByRole("heading", { name: "Edits 1", exact: true }).waitFor();
  await page.getByText("Changes (1)").waitFor();
  await shot("c-after");
});
test("undo brings both back", async () => {
  await page.getByText(/^Undo \(/).click();
  await page.getByRole("heading", { name: "Edits 5", exact: true }).waitFor();
});
test("close returns to the schema", async () => {
  await page.getByRole("button", { name: "Close", exact: true }).click();
  await page.waitForURL(u => !u.toString().includes("view=changes"));
});
test("picking a schema in the list closes the changes view", async () => {
  await page.getByText(/^Changes \(/).click();
  await page.waitForURL(/view=changes/);
  // the list shows the changed filter: Device is in it
  await page.locator("#schema-list").getByText("Device", { exact: true }).click();
  await page.waitForURL(u => !u.toString().includes("view=changes") && u.searchParams.get("s") === "Device");
  await page.getByRole("heading", { name: /^Members \d+$/ }).waitFor();
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
