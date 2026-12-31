// Saving a workspace whose file does not come from the taxonomy repository (design doc, GitHub
// integration, Saving): its changes are made on main as it is now, so nothing merged since is
// undone. GitHub is a fake; what it is sent is what is checked.
import { test, expect } from "@playwright/test";
import fs from "node:fs";
import yaml from "js-yaml";

// a save here reads the whole file twice, which takes seconds while other tests run beside it
test.beforeEach(({ page }) => page.setDefaultTimeout(15000));

// each test has a page of its own, and fails on any error in it
const errors = [];
test.beforeEach(({ page }) => { page.on("pageerror", e => errors.push(e.message)); });
test.afterEach(() => expect(errors.splice(0)).toEqual([]));

const repo = "reepoi/Orange-Button-Taxonomy";
const fork = "bob/Taxonomy-Copy";
const bundled = fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8");
const change = edit => { const doc = yaml.load(bundled); edit(doc.components.schemas); return yaml.dump(doc, { lineWidth: -1 }); };
const object = description => ({ type: "object", description, properties: { ACInput: { $ref: "#/components/schemas/ACInput" } } });
const withNew = change(s => { s.AaaNewer = object("Merged meanwhile."); }).replace(/version: .*/, "version: 9.9.9");

// files: commit -> the taxonomy it holds; what a save commits lands in saved
async function gitHub(page, files, { related = true } = {}) {
  const fake = { saved: [], parents: [] };
  await page.route("https://api.github.com/**", async route => {
    const headers = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "*" };
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fulfill({ status: 204, headers });
    const url = new URL(req.url());
    const path = decodeURIComponent(url.pathname);
    const body = req.postData() ? JSON.parse(req.postData()) : null;
    const json = (status, body) => route.fulfill({ status, headers, json: body });
    const text = body => route.fulfill({ status: 200, headers, body });
    if (path === "/user") return json(200, { login: "tester", name: "Test Er" });
    if (path === `/repos/${repo}`) return json(200, { full_name: repo, default_branch: "main", permissions: { push: true } });
    if (path === `/repos/${repo}/commits/main`) return text("main-sha");
    if (path === `/repos/${fork}/branches/units`) return json(200, { commit: { sha: "fork-sha" } });
    if (path === `/repos/${repo}/compare/main...fork-sha`) {
      return related ? json(200, { merge_base_commit: { sha: "old-sha" } }) : json(404, { message: "Not Found" });
    }
    if (path.endsWith("/contents/Master-OB-OpenAPI.yaml")) {
      const file = files[url.searchParams.get("ref")];
      return file ? text(file) : json(404, { message: "Not Found" });
    }
    if (path.includes("/git/commits/")) return json(200, { tree: { sha: "tree-0" } });
    if (path.endsWith("/git/blobs")) { fake.saved.push(body.content); return json(201, { sha: "blob-1" }); }
    if (path.endsWith("/git/trees")) return json(201, { sha: "tree-1" });
    if (path.endsWith("/git/commits")) { fake.parents.push(...body.parents); return json(201, { sha: "saved-1" }); }
    if (path.includes("/git/refs")) return json(201, { ref: "x" });
    return json(404, { message: `the fake has no ${req.method()} ${path}` });
  });
  fake.schemas = () => yaml.load(fake.saved.at(-1)).components.schemas;
  return fake;
}

const dialog = page => page.getByRole("dialog");
const loaded = page => page.getByText(/^[0-9]+ schemas$/).waitFor();

async function describe(page, text) {
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await page.getByLabel("Description").fill(text);
  await page.getByLabel("Description").blur();
  await page.getByText("Undo (1)").waitFor();
}

async function save(page, check) {
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#save-branch").fill("mine");
  if (check) await check();
  await dialog(page).getByRole("button", { name: "Save", exact: true }).click();
}

test("a save of the bundled file keeps what was merged since, and the workspace has it too", async ({ page }) => {
  const fake = await gitHub(page, { "main-sha": withNew });
  await page.goto("/bundled");
  await loaded(page);
  await describe(page, "Mine.");
  await save(page);
  await page.locator("#saved-branch-link").waitFor();
  await expect(page.locator("#saved-theirs")).toContainText("newer change");
  expect(fake.parents).toEqual(["main-sha"]);
  expect(fake.schemas().ACInput.description).toBe("Mine.");
  expect(fake.schemas().AaaNewer.description).toBe("Merged meanwhile.");
  // the workspace is what was saved, with nothing left to save; Undo is still one's own edit
  await page.getByRole("button", { name: "Done" }).last().click();
  await expect(page.locator("#schema-list").getByText("AaaNewer", { exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Save to GitHub…" })).toHaveCount(0);
  await page.getByText("Undo (1)").click();
  await page.getByText("Changes (1)").waitFor();
  await expect(page.locator("#schema-list").getByText("AaaNewer", { exact: true })).toBeVisible();
  // and a second save, onto the branch, still holds all that main had, its version too
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await dialog(page).getByRole("button", { name: "Save", exact: true }).click();
  await page.locator("#saved-branch-link").waitFor();
  expect(fake.saved.map(text => yaml.load(text).info.version)).toEqual(["9.9.9", "9.9.9"]);
  expect(fake.schemas().AaaNewer.description).toBe("Merged meanwhile.");
  expect(fake.schemas().ACInput.description).not.toBe("Mine.");
});

test("a change that touches what changed on main is not saved, and the workspace stays as it was", async ({ page }) => {
  const fake = await gitHub(page, { "main-sha": change(s => { s.ACInput.description = "Theirs."; s.AaaNewer = object("Merged meanwhile."); }) });
  await page.goto("/bundled");
  await loaded(page);
  await describe(page, "Mine.");
  await save(page);
  await dialog(page).getByText(/Nothing was saved\. main has changed since .*ACInput/).waitFor();
  expect(fake.saved).toEqual([]);
  await dialog(page).getByRole("button", { name: "Cancel" }).click();
  await page.getByText("Changes (1)").waitFor();
  await expect(page.getByLabel("Description")).toHaveValue("Mine.");
  await expect(page.locator("#schema-list").getByText("AaaNewer", { exact: true })).toHaveCount(0);
});

test("a branch of a fork is saved as its changes since it left main", async ({ page }) => {
  const theirBranch = change(s => { s.AaaForked = object("From the fork."); });
  const fake = await gitHub(page, { "fork-sha": theirBranch, "old-sha": bundled, "main-sha": withNew });
  await page.goto(`/gh/${fork}/tree/units`);
  await loaded(page);
  await describe(page, "Mine.");
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#save-onto").getByRole("radio", { name: "Commit to a new branch" }).click();
  await page.locator("#save-branch").fill("mine");
  await dialog(page).getByRole("button", { name: "Save", exact: true }).click();
  await page.locator("#saved-branch-link").waitFor();
  expect(fake.parents).toEqual(["main-sha"]);
  expect(fake.schemas().ACInput.description).toBe("Mine.");
  expect(Object.keys(fake.schemas())).toEqual(expect.arrayContaining(["AaaForked", "AaaNewer"]));
});

test("a branch with nothing in common with main is not saved over it", async ({ page }) => {
  const fake = await gitHub(page, { "fork-sha": bundled, "main-sha": withNew }, { related: false });
  await page.goto(`/gh/${fork}/tree/units`);
  await loaded(page);
  await describe(page, "Mine.");
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#save-onto").getByRole("radio", { name: "Commit to a new branch" }).click();
  await page.locator("#save-branch").fill("mine");
  await dialog(page).getByRole("button", { name: "Save", exact: true }).click();
  await dialog(page).getByText(`${fork} has no taxonomy in common with main`, { exact: false }).waitFor();
  expect(fake.saved).toEqual([]);
});

test("a file from disk is saved whole, and the form says so", async ({ page }) => {
  const fake = await gitHub(page, { "main-sha": withNew });
  await page.goto("/");
  const chooser = page.waitForEvent("filechooser");
  await page.getByRole("button", { name: /file…/ }).first().click();
  await (await chooser).setFiles({ name: "mine.yaml", mimeType: "application/yaml", buffer: Buffer.from(change(s => { s.AaaOffline = object("Written offline."); })) });
  await loaded(page);
  await describe(page, "Mine.");
  await save(page, () => expect(page.locator("#save-whole")).toContainText("anything on the default branch that it lacks is removed"));
  await page.locator("#saved-branch-link").waitFor();
  // work done before the file was opened is in it; the form had warned of what is not
  expect(Object.keys(fake.schemas())).toContain("AaaOffline");
  expect(Object.keys(fake.schemas())).not.toContain("AaaNewer");
});

test("what main holds that breaks a rule does not stop a save, and shows as a problem", async ({ page }) => {
  // an item type with no primitives, which only a merge can leave there
  await gitHub(page, { "main-sha": change(s => { s.AaaBroken = { type: "object" }; }) });
  await page.goto("/bundled");
  await loaded(page);
  await describe(page, "Mine.");
  await save(page);
  await page.locator("#saved-theirs").waitFor();
  await page.getByRole("button", { name: "Done" }).last().click();
  await page.locator("#search").fill("kind:any problems ");
  await expect(page.locator("#schema-list").getByText("AaaBroken", { exact: true })).toBeVisible();
});

test("the warning is only for a file from disk", async ({ page }) => {
  await gitHub(page, { "main-sha": withNew });
  await page.goto("/bundled");
  await loaded(page);
  await describe(page, "Mine.");
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#save-branch").waitFor();
  await expect(page.locator("#save-whole")).toHaveCount(0);
});
