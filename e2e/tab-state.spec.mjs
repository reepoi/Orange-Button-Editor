// Each tab keeps its own state: its search, the schema it shows, its changes and its forms. An
// answer goes to the tab that asked, whichever is on screen when it comes (design doc,
// Workspaces). GitHub is a fake whose answer to a save a test can hold back.
import { test, expect } from "@playwright/test";
import fs from "node:fs";
import { continueWithGitHub, fakeSignIn } from "./fake-sign-in.mjs";

test.beforeEach(({ page }) => page.setDefaultTimeout(6000));

// each test has a page of its own, and fails on any error in it
const errors = [];
test.beforeEach(({ page }) => { page.on("pageerror", e => errors.push(e.message)); });
test.afterEach(() => expect(errors.splice(0)).toEqual([]));

const repo = "reepoi/Orange-Button-Taxonomy";
const R = `/repos/${repo}`;
const bundled = fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8");

async function gitHub(page) {
  const fake = { hold: null, holdPulls: null, saves: 0, reviews: [], opened: 0, limited: false };
  const pull = {
    number: 8, title: "Mine", html_url: `https://github.com/${repo}/pull/8`, user: { login: "tester" },
    state: "open", merged: false, draft: false, mergeable: true, mergeable_state: "clean",
    base: { ref: "main", sha: "main-sha" },
    head: { ref: "units", sha: "units-sha", label: "reepoi:units", repo: { full_name: repo } },
  };
  await fakeSignIn(page);
  await page.route("https://api.github.com/**", async route => {
    const headers = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "*" };
    const req = route.request();
    const method = req.method();
    if (method === "OPTIONS") return route.fulfill({ status: 204, headers });
    const path = decodeURIComponent(new URL(req.url()).pathname);
    const json = (status, body) => route.fulfill({ status, headers, json: body });
    const text = body => route.fulfill({ status: 200, headers, body });
    if (path === "/user") return json(200, { login: "tester", name: "Test Er" });
    if (path === R) return json(200, { full_name: repo, default_branch: "main", permissions: { push: true } });
    if (path === `${R}/pulls/8`) { if (fake.holdPulls) await fake.holdPulls; return json(200, pull); }
    if (path === `${R}/pulls/12`) return json(200, { ...pull, number: 12 });
    if (path === `${R}/pulls` && method === "POST") { fake.opened++; if (fake.holdPulls) await fake.holdPulls; return json(201, { ...pull, number: 12 }); }
    if (path === `${R}/pulls/8/reviews`) { fake.reviews.push(JSON.parse(req.postData())); return json(200, { id: 1 }); }
    if (path === `${R}/forks`) return fake.limited ? json(403, { message: "API rate limit exceeded" }) : json(200, [{ owner: { login: "alice" }, name: "OB", default_branch: "main" }]);
    if (path === `${R}/pulls` && fake.limited) return json(403, { message: "API rate limit exceeded" });
    if (path === `${R}/pulls`) return json(200, [pull]);
    if (path.startsWith(`${R}/compare/`)) return json(200, { merge_base_commit: { sha: "main-sha" } });
    if (path === `${R}/commits/main`) return text("main-sha");
    if (path.includes("/contents/Master-OB-OpenAPI.yaml")) return text(bundled);
    if (path.includes("/git/commits/")) return json(200, { tree: { sha: "tree-0" } });
    if (path.endsWith("/git/blobs")) return json(201, { sha: "blob-1" });
    if (path.endsWith("/git/trees")) { if (fake.hold) await fake.hold; return json(201, { sha: "tree-1" }); }
    if (path.endsWith("/git/commits")) return json(201, { sha: `saved-${++fake.saves}` });
    if (path.includes("/git/refs")) return json(200, { ref: "x" });
    return json(404, { message: `the fake has no ${method} ${path}` });
  });
  fake.holdSaves = () => { let release; fake.hold = new Promise(r => { release = r; }); return () => { fake.hold = null; release(); }; };
  fake.holdPull = () => { let release; fake.holdPulls = new Promise(r => { release = r; }); return () => { fake.holdPulls = null; release(); }; };
  return fake;
}

const tabs = page => page.locator("#workspace-tabs");
const tab = (page, name) => tabs(page).getByRole("link", { name, exact: true });
const list = page => page.locator("#schema-list");
const loaded = page => page.getByText(/^[0-9]+ schemas$/).waitFor();
const description = page => page.getByLabel("Description");
const B = "Master-OB-OpenAPI.yaml";

// the bundled file and pull request #8, each in a tab; #8 on screen
async function twoTabs(page) {
  const fake = await gitHub(page);
  await page.goto("/bundled");
  await loaded(page);
  await page.getByRole("link", { name: "Orange Button Taxonomy Editor" }).click();
  await page.getByRole("link", { name: /Mine/ }).first().click();
  await page.waitForURL(/\/pull\/8/);
  await loaded(page);
  return fake;
}

async function signIn(page) {
  await page.getByRole("button", { name: "Sign in to GitHub" }).click();
  await continueWithGitHub(page);
  await expect(page.getByRole("dialog")).toHaveCount(0);
}

async function describe(page, schema, text) {
  await page.locator("#schema-list").getByText(schema, { exact: true }).click();
  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await description(page).fill(text);
  await description(page).blur();
}

test("a tab returns to the search and the schema it was left on", async ({ page }) => {
  await twoTabs(page);
  await tab(page, B).click();
  await page.locator("#search").fill("Mass");
  await page.waitForURL(/q=Mass/);
  await list(page).getByText("Mass", { exact: true }).first().click();
  await page.waitForURL(/s=Mass/);

  await tab(page, "#8").click();
  await page.waitForURL(/\/pull\/8/);
  await expect(page.locator("#search")).toHaveValue("");
  await expect(list(page).getByText("ACInput", { exact: true })).toBeVisible();

  await tab(page, B).click();
  await expect(page).toHaveURL(/\/bundled\?.*q=Mass/);
  await expect(page).toHaveURL(/s=Mass/);
  await expect(page.locator("#search")).toHaveValue("Mass");
  await expect(list(page).getByText("ACInput", { exact: true })).toHaveCount(0);

  // from the start screen too, where opening a file that is open goes to its tab
  await page.getByRole("link", { name: "Orange Button Taxonomy Editor" }).click();
  await page.getByRole("button", { name: `Open ${B}` }).click();
  await expect(page).toHaveURL(/\/bundled\?.*q=Mass/);
});

test("an edit counts in the tab it was made in, though another is on screen when its answer comes", async ({ page }) => {
  await twoTabs(page);
  await tab(page, B).click();
  await list(page).getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await description(page).fill("Edited, then left at once");
  // leaving the field applies the edit; the tab is clicked before any answer
  await page.evaluate(() => {
    document.activeElement.blur();
    [...document.querySelectorAll("#workspace-tabs a")].find(a => a.textContent.startsWith("#8")).click();
  });
  await page.waitForURL(/\/pull\/8/);
  await expect(tab(page, `${B} ●`)).toBeVisible();
  await expect(tab(page, "#8")).toHaveAttribute("aria-current", "page");
  await expect(page.getByRole("button", { name: /Undo/ })).toHaveCount(0);

  // so closing it asks first
  await page.getByRole("button", { name: `Close ${B}` }).click();
  await expect(page.getByRole("dialog")).toBeVisible();
});

test("a form open on one schema is not there on the next", async ({ page }) => {
  await gitHub(page);
  await page.goto("/bundled");
  await loaded(page);
  await list(page).getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await page.getByText("+ Add a member").click();
  await expect(page.getByRole("textbox", { name: "Schema", exact: true })).toBeVisible();
  await page.locator("#search").fill("Device");
  await list(page).getByText("Device", { exact: true }).first().click();
  await page.waitForURL(/s=Device/);
  await expect(page.getByText("+ Add a member")).toBeVisible();
  await expect(page.getByRole("textbox", { name: "Schema", exact: true })).toHaveCount(0);
});

test("a save finishes in the tab it was started in, its dialog closed and another tab on screen", async ({ page }) => {
  const fake = await twoTabs(page);
  await signIn(page);
  await tab(page, B).click();
  await describe(page, "ACInput", "Saved from the bundled file");
  await expect(tab(page, `${B} ●`)).toBeVisible();
  const release = fake.holdSaves();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#save-branch").fill("my-edits");
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  // Close, not Cancel: it does not stop the save
  await page.getByRole("dialog").getByRole("button", { name: /^(Close|Cancel)$/ }).click();
  await tab(page, "#8").click();
  await page.waitForURL(/\/pull\/8/);
  release();
  await expect(tab(page, "my-edits")).toBeVisible();
  await expect(tab(page, "#8")).toHaveAttribute("aria-current", "page");
  await expect(tabs(page).getByRole("link")).toHaveCount(3); // the two tabs and the +
  expect(new URL(page.url()).pathname).toContain("/pull/8");
});

test("a pull request saved onto its branch stays its pull request, though its dialog was closed", async ({ page }) => {
  const fake = await twoTabs(page);
  await signIn(page);
  await describe(page, "ACInput", "Saved onto the pull request");
  await expect(tab(page, "#8 ●")).toBeVisible();
  const release = fake.holdSaves();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  // Close, not Cancel: it does not stop the save
  await page.getByRole("dialog").getByRole("button", { name: /^(Close|Cancel)$/ }).click();
  release();
  await expect(tab(page, "#8")).toBeVisible();
  expect(fake.saves).toBe(1);
  await expect(page).toHaveURL(/\/pull\/8/);
});

test("a late answer about a pull request does not make a workspace saved as a branch that pull request again", async ({ page }) => {
  const fake = await twoTabs(page);
  await signIn(page);
  await expect(page.locator("#pull-bar")).toBeVisible();
  await describe(page, "ACInput", "For a branch of its own");
  await expect(tab(page, "#8 ●")).toBeVisible();
  const release = fake.holdPull();
  const asked = page.waitForRequest(/\/pulls\/8$/);
  await page.getByRole("button", { name: "Refresh", exact: true }).click();
  await asked;
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByText("Commit to a new branch").click();
  await page.locator("#save-branch").fill("my-edits");
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  await expect(tab(page, "my-edits")).toBeVisible();
  await expect(page.locator("#pull-bar")).toHaveCount(0);
  const answered = page.waitForResponse(/\/pulls\/8$/);
  release();
  await answered;
  await page.waitForTimeout(500);
  await expect(page.locator("#pull-bar")).toHaveCount(0);
});

test("a workspace is not saved while a pull request is being opened from it", async ({ page }) => {
  const fake = await twoTabs(page);
  await signIn(page);
  await tab(page, B).click();
  await describe(page, "ACInput", "In the pull request");
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#save-branch").fill("my-edits");
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  await expect(tab(page, "my-edits")).toBeVisible();
  const release = fake.holdPull();
  await page.getByRole("dialog").getByRole("button", { name: "Open a pull request…" }).click();
  await page.getByRole("button", { name: "Open pull request", exact: true }).click();
  await expect.poll(() => fake.opened).toBe(1);
  await page.getByRole("dialog").getByRole("button", { name: /^(Close|Cancel)$/ }).click();
  await description(page).fill("Not in it yet");
  await description(page).blur();
  await expect(tab(page, "my-edits ●")).toBeVisible();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByText("Commit to a new branch").click();
  await page.locator("#save-branch").fill("another");
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.getByRole("dialog")).toContainText("still being sent to GitHub");
  expect(fake.saves).toBe(1);
  release();
  await page.waitForURL(/\/pull\/12/);
  // the form is still there, and now it can be, onto the pull request's branch
  await page.getByText("Commit to my-edits").click();
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  await expect.poll(() => fake.saves).toBe(2);
});

test("the open pull requests are asked for again after a failure: on signing in, and on coming back", async ({ page }) => {
  const fake = await gitHub(page);
  const pulls = page.locator("#open-pulls");
  fake.limited = true;
  await page.goto("/");
  await expect(pulls).toContainText("rate limit");
  await page.getByRole("button", { name: `Open ${B}` }).click();
  await loaded(page);
  fake.limited = false;
  await page.getByRole("link", { name: "Orange Button Taxonomy Editor" }).click();
  await expect(pulls).toContainText("Mine");
  fake.limited = true;
  await page.goto("/");
  await expect(pulls).toContainText("rate limit");
  fake.limited = false;
  await signIn(page);
  await expect(pulls).toContainText("Mine");
});

test("suggestions are asked for again on entering a field after they could not be had", async ({ page }) => {
  const fake = await gitHub(page);
  const owners = page.locator("#source-owner-options [role=option]");
  await page.goto("/");
  fake.limited = true;
  const refused = page.waitForResponse(/\/forks\?/);
  await page.locator("#source-owner").click();
  await refused;
  await expect(owners).toHaveText(["reepoithe taxonomy repository"]);
  await page.locator("#source-owner").blur();
  fake.limited = false;
  await page.locator("#source-owner").click();
  await expect(owners).toHaveText(["reepoithe taxonomy repository", "alicehas a fork"]);
});

test("an opened file's StartTime that is not a date-time can be made one", async ({ page }) => {
  const dated = bundled.replace(/(\n        StartTime:\n          type: string\n          format: )date-time/, "$1date");
  expect(dated).not.toBe(bundled);
  await page.goto("/");
  const chooser = page.waitForEvent("filechooser");
  await page.getByRole("button", { name: /file…/ }).first().click();
  await (await chooser).setFiles({ name: "mine.yaml", mimeType: "application/yaml", buffer: Buffer.from(dated) });
  await loaded(page);
  await page.locator("#search").fill("kind:any TimeInterval ");
  await list(page).getByText("TimeIntervalItemType", { exact: true }).click();
  const problem = page.getByText("StartTime is not a date-time").first();
  await problem.waitFor();
  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await page.getByText("Make it one", { exact: true }).click();
  await expect(page.getByText("StartTime is not a date-time")).toHaveCount(0);
  await expect(page.getByText("Always a date-time.")).toHaveCount(2);
});

// the save form is filled in, sent and closed, with GitHub's answer held back
async function startSave(page, fake, branch) {
  const release = fake.holdSaves();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#save-branch").fill(branch);
  await page.getByRole("dialog").getByRole("button", { name: "Save", exact: true }).click();
  await page.getByRole("dialog").getByRole("button", { name: /^(Close|Cancel)$/ }).click();
  return release;
}

test("a file can be read and not edited while it is being saved, and another can be edited", async ({ page }) => {
  const fake = await twoTabs(page);
  await signIn(page);
  await tab(page, B).click();
  await describe(page, "ACInput", "Saved");
  const release = await startSave(page, fake, "my-edits");
  const editing = [
    description(page), page.getByText("+ New schema"),
    ...["Edit", "Done", "Rename…", "Undo (1)"].map(name => page.getByRole("button", { name, exact: true })),
  ];
  await expect(page.locator("#saving")).toBeVisible();
  for (const control of editing) await expect(control).toHaveCount(0);
  await page.getByText("Changes (1)").click();
  await page.getByText("Show, to take one back").click();
  await expect(page.getByText("Hide", { exact: true })).toBeVisible();
  await expect(page.getByText("Take back", { exact: true })).toHaveCount(0);
  await page.locator("#search").fill("Device");
  await list(page).getByText("Device", { exact: true }).first().click();
  await expect(page).toHaveURL(/s=Device/);

  await tab(page, "#8").click();
  await expect(page.locator("#saving")).toHaveCount(0);
  await expect(page.getByText("+ New schema")).toBeVisible();
  await tab(page, `${B} ●`).click();
  release();
  await expect(tab(page, "my-edits")).toBeVisible();
  await expect(page.locator("#saving")).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Undo (1)" })).toBeVisible();
  // still in edit mode, as before the save
  await description(page).fill("After the save");
  await description(page).blur();
  await expect(tab(page, "my-edits ●")).toBeVisible();
});

for (const where of ["the saving tab", "another tab"]) {
  test(`signing out in ${where} waits for the save`, async ({ page }) => {
    const fake = await twoTabs(page);
    await signIn(page);
    await tab(page, B).click();
    const other = await page.context().newPage();
    await gitHub(other);
    await other.goto("/");
    const all = [page, other];
    for (const p of all) await expect(p.locator("#signed-in-as")).toHaveText("@tester");
    await describe(page, "ACInput", "Saved");
    const release = await startSave(page, fake, "my-edits");
    const from = where === "another tab" ? other : page;
    await from.getByRole("button", { name: "Sign out" }).click();
    await expect(from.getByText("Signing out once nothing is being sent to GitHub…")).toBeVisible();
    await page.waitForTimeout(300);
    for (const p of all) await expect(p.locator("#signed-in-as")).toHaveText("@tester");
    expect(fake.saves).toBe(0);
    release();
    await expect(tab(page, "my-edits")).toBeVisible();
    for (const p of all) await expect(p.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
    expect(fake.saves).toBe(1);
  });
}

test("a tab that signs out during another's save, and is reloaded before it is done, has signed out both", async ({ page }) => {
  const fake = await twoTabs(page);
  await signIn(page);
  await tab(page, B).click();
  const other = await page.context().newPage();
  await gitHub(other);
  await other.goto("/");
  await expect(other.locator("#signed-in-as")).toHaveText("@tester");
  await describe(page, "ACInput", "Saved");
  const release = await startSave(page, fake, "my-edits");
  await other.getByRole("button", { name: "Sign out" }).click();
  await other.reload();
  await expect(other.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
  await expect(page.locator("#signed-in-as")).toHaveText("@tester");
  release();
  await expect(tab(page, "my-edits")).toBeVisible();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
  expect(fake.saves).toBe(1);
});
