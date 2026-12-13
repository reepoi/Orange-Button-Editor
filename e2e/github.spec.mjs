// GitHub: signing in with a pasted token, opening a branch, saving as a pull request. GitHub
// is a fake answering in the page (page.route), so no request leaves the machine; it records
// what the editor sent. The steps run in order on one page, each building on the last.
import { test, expect } from "@playwright/test";
import fs from "node:fs";
import yaml from "../core/node_modules/js-yaml/dist/js-yaml.mjs";

test.describe.configure({ mode: "serial" });

const repo = "reepoi/Orange-Button-Taxonomy";
const mainSha = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678";
// the repository holds the JSON the YAML was converted from
const json = JSON.stringify(yaml.load(fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8")), null, 2);

// a branch still in the format from before the YAML conversion
const legacySha = "0f0e0d0c0b0a09080706050403020100ffeeddcc";
const legacyJson = JSON.stringify({ openapi: "3.0.1", components: { schemas: { ValueNumber: { type: "number" } } } });

const fake = { push: true, forkExists: false, takenBranches: new Set(["taken"]), sent: [] };
let page;
const errors = [];

function answer(route, status, body) {
  return route.fulfill({
    status,
    headers: { "Access-Control-Allow-Origin": "*", "Content-Type": typeof body === "string" ? "text/plain" : "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

async function gitHub(route) {
  const req = route.request();
  const url = new URL(req.url());
  const path = url.pathname;
  const method = req.method();
  if (method === "OPTIONS") {
    return route.fulfill({ status: 204, headers: { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "*" } });
  }
  const auth = req.headers()["authorization"];
  const body = req.postData() ? JSON.parse(req.postData()) : null;
  fake.sent.push({ method, path, query: url.search, auth, accept: req.headers()["accept"], body });
  const R = `/repos/${repo}`;
  if (path === "/user") {
    return auth === "Bearer good-token"
      ? answer(route, 200, { login: "tester", name: "Test Er" })
      : answer(route, 401, { message: "Bad credentials" });
  }
  if (method === "GET" && path === `${R}/commits/main`) return answer(route, 200, mainSha);
  if (method === "GET" && path === `${R}/commits/legacy`) return answer(route, 200, legacySha);
  if (method === "GET" && path === `${R}/contents/Master-OB-OpenAPI.json` && url.search === `?ref=${legacySha}`) {
    return answer(route, 200, legacyJson);
  }
  if (method === "GET" && path === `${R}/contents/Master-OB-OpenAPI.yaml`) return answer(route, 404, { message: "Not Found" });
  if (method === "GET" && path === `${R}/contents/Master-OB-OpenAPI.json`) return answer(route, 200, json);
  if (method === "GET" && path === R) return answer(route, 200, { full_name: repo, default_branch: "main", permissions: { push: fake.push } });
  if (method === "GET" && path === "/repos/tester/Orange-Button-Taxonomy") {
    return fake.forkExists
      ? answer(route, 200, { full_name: "tester/Orange-Button-Taxonomy", parent: { full_name: repo } })
      : answer(route, 404, { message: "Not Found" });
  }
  if (method === "POST" && path === `${R}/forks`) { fake.forkExists = true; return answer(route, 202, {}); }
  if (method === "GET" && path === `${R}/forks`) {
    return answer(route, 200, [
      { owner: { login: "bob" }, name: "Orange-Button-Taxonomy", default_branch: "main" },
      { owner: { login: "alice" }, name: "OB-Taxonomy", default_branch: "dev" },
    ]);
  }
  if (method === "GET" && path === "/repos/alice/OB-Taxonomy") return answer(route, 200, { default_branch: "dev" });
  if (method === "GET" && path === "/repos/alice/OB-Taxonomy/branches") {
    return answer(route, 200, [{ name: "feature/units" }, { name: "dev" }]);
  }
  if (method === "GET" && path === "/repos/alice/OB-Taxonomy/tags") return answer(route, 200, [{ name: "v1.0" }]);
  const git = path.match(/^\/repos\/([^/]+\/[^/]+)\/git\/(\w+)(?:\/(\w+))?$/);
  if (git) {
    const [, , kind, sha] = git;
    if (method === "GET" && kind === "commits") return answer(route, 200, { sha, tree: { sha: "base-tree" } });
    if (kind === "blobs") {
      return fake.readOnly
        ? answer(route, 403, { message: "Resource not accessible by personal access token" })
        : answer(route, 201, { sha: "new-blob" });
    }
    if (kind === "trees") return answer(route, 201, { sha: "new-tree" });
    if (kind === "commits") return answer(route, 201, { sha: "new-commit" });
    if (kind === "refs") {
      const name = body.ref.replace("refs/heads/", "");
      return fake.takenBranches.has(name)
        ? answer(route, 422, { message: "Reference already exists" })
        : answer(route, 201, { ref: body.ref });
    }
  }
  if (method === "POST" && path === `${R}/pulls`) return answer(route, 201, { number: 7, html_url: `https://github.com/${repo}/pull/7` });
  return answer(route, 500, { message: `the fake has no ${method} ${path}` });
}

const sent = (method, pathPart) => fake.sent.filter(s => s.method === method && s.path.includes(pathPart));

test.beforeAll(async ({ browser, baseURL }) => {
  page = await browser.newPage({ baseURL });
  page.setDefaultTimeout(8000);
  page.on("pageerror", e => errors.push(e.message));
  await page.route("https://api.github.com/**", gitHub);
  await page.goto("/");
});

test.afterAll(async () => {
  await page?.context().close();
});

test("main opens from the taxonomy repository, read from its JSON at the commit main names", async () => {
  // the start screen's GitHub fields hold the taxonomy repository and main at first
  await expect(page.locator("#source-owner")).toHaveValue("reepoi");
  await expect(page.locator("#source-repo")).toHaveValue("Orange-Button-Taxonomy");
  await expect(page.locator("#source-ref")).toHaveValue("main");
  await page.getByRole("button", { name: "Open", exact: true }).click();
  await page.waitForURL(`/gh/${repo}/tree/main`);
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  await page.getByText(`Opened from Master-OB-OpenAPI.json in ${repo} at main (a1b2c3d).`).waitFor();
  // the YAML was tried first, both at the commit, without a token
  expect(sent("GET", "/contents/").map(s => s.path + s.query)).toEqual([
    `/repos/${repo}/contents/Master-OB-OpenAPI.yaml?ref=${mainSha}`,
    `/repos/${repo}/contents/Master-OB-OpenAPI.json?ref=${mainSha}`,
  ]);
  expect(fake.sent.every(s => s.auth === undefined)).toBe(true);
  // the tab is titled with the branch
  await expect(page.locator("#workspace-tabs").getByRole("link", { name: "main" })).toHaveAttribute("aria-current", "page");
});

test("a token GitHub refuses is not kept", async () => {
  await page.getByRole("button", { name: "Sign in to GitHub" }).click();
  await page.locator("#github-token").fill("wrong-token");
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByText("GitHub did not accept the token.", { exact: false }).waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
});

test("no Save before there are changes; Save asks to sign in first, then for the branch and title", async () => {
  await expect(page.getByRole("button", { name: "Save to GitHub…" })).toHaveCount(0);
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("Saved from a test.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByText("Undo (1)").waitFor();
  await page.getByRole("button", { name: "Done" }).click();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByRole("dialog").getByText("Sign in to GitHub", { exact: true }).waitFor();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#signed-in-as").getByText("@tester").waitFor();
  await page.getByRole("dialog").getByText("Save to GitHub", { exact: true }).waitFor();
  expect(await page.locator("#save-branch").inputValue()).toMatch(/^taxonomy-edits-\d{8}-\d{4}$/);
});

test("a branch that exists is refused, and nothing is opened", async () => {
  await page.locator("#save-branch").fill("taken");
  await page.locator("#save-title").fill("Describe ACInput");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText(`A branch named taken already exists in ${repo}. Choose another name.`).waitFor();
  expect(sent("POST", "/pulls")).toEqual([]);
});

test("a token that can only read is told which permission it lacks", async () => {
  fake.readOnly = true;
  await page.locator("#save-branch").fill("read-only");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByText(`The token is not allowed to do this (POST /repos/${repo}/git/blobs: Resource not accessible by personal access token).`, { exact: false }).waitFor();
  await expect(dialog).toContainText(`To commit, a fine-grained token needs Contents set to Read and write on ${repo}.`);
  await expect(dialog).toContainText(`Repository access is "Public repositories" can only read`);
  await expect(dialog).toContainText("A classic token needs the public_repo scope.");
  expect(sent("POST", "/pulls")).toEqual([]);
  fake.readOnly = false;
});

test("Save commits the YAML on a new branch from the workspace's commit and opens a pull request", async () => {
  fake.sent = [];
  await page.locator("#save-branch").fill("describe-acinput");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.locator("#pull-request-link")).toHaveText("pull request #7");
  await expect(page.locator("#pull-request-link")).toHaveAttribute("href", `https://github.com/${repo}/pull/7`);
  await page.getByText(`The branch describe-acinput in ${repo} holds the change.`).waitFor();
  // every call carried the token
  expect(fake.sent.every(s => s.auth === "Bearer good-token")).toBe(true);
  // the YAML, as Export writes it, with the change, beside the JSON
  const [blob] = sent("POST", "/git/blobs");
  expect(blob.body.encoding).toBe("utf-8");
  expect(blob.body.content.startsWith("openapi: 3.2.1\n")).toBe(true);
  expect(blob.body.content).toContain("    ACInput:\n      description: Saved from a test.\n");
  const [tree] = sent("POST", "/git/trees");
  expect(tree.body).toEqual({ base_tree: "base-tree", tree: [{ path: "Master-OB-OpenAPI.yaml", mode: "100644", type: "blob", sha: "new-blob" }] });
  // on the commit the workspace was opened from
  expect(sent("GET", "/git/commits/")[0].path).toBe(`/repos/${repo}/git/commits/${mainSha}`);
  const [commit] = sent("POST", "/git/commits");
  expect(commit.body).toEqual({ message: "Describe ACInput", tree: "new-tree", parents: [mainSha] });
  expect(sent("POST", "/git/refs")[0].body).toEqual({ ref: "refs/heads/describe-acinput", sha: "new-commit" });
  // with write access the branch is in the repository itself; the description is the change log
  const [pull] = sent("POST", "/pulls");
  expect(pull.path).toBe(`/repos/${repo}/pulls`);
  expect(pull.body.head).toBe("describe-acinput");
  expect(pull.body.base).toBe("main");
  expect(pull.body.title).toBe("Describe ACInput");
  expect(pull.body.body).toContain("## Changes\n\n- ");
  expect(pull.body.body).toContain("ACInput");
  await page.getByRole("button", { name: "Done" }).click();
});

test("without write access the editor makes a fork, saves there, and opens the pull request from it", async () => {
  fake.push = false;
  fake.sent = [];
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#save-branch").fill("from-a-fork");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText("The branch from-a-fork in tester/Orange-Button-Taxonomy holds the change.").waitFor({ timeout: 15000 });
  expect(sent("POST", "/forks").map(s => s.path)).toEqual([`/repos/${repo}/forks`]);
  expect(sent("POST", "/git/refs")[0].path).toBe("/repos/tester/Orange-Button-Taxonomy/git/refs");
  const [pull] = sent("POST", "/pulls");
  expect(pull.path).toBe(`/repos/${repo}/pulls`);
  expect(pull.body.head).toBe("tester:from-a-fork");
  await page.getByRole("button", { name: "Done" }).click();
});

test("Sign out forgets the token", async () => {
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
  fake.sent = [];
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByRole("dialog").getByText("Sign in to GitHub", { exact: true }).waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
  expect(fake.sent).toEqual([]);
});

test("a reload reopens the branch from its URL, signed out", async () => {
  fake.sent = [];
  await page.goto(`/gh/${repo}/tree/main`);
  await page.getByText(`Opened from Master-OB-OpenAPI.json in ${repo} at main (a1b2c3d).`).waitFor();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
  expect(sent("GET", "/contents/").length).toBe(2);
});

test("the start screen suggests owners, their forks and branches, and opens what is chosen", async () => {
  await page.goto("/");
  await page.getByRole("button", { name: "Sign in to GitHub" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#signed-in-as").getByText("@tester").waitFor();
  const options = id => page.locator(`#${id}-options [role=option]`);
  // owners: the taxonomy repository's, the person signed in, the owners of its forks
  await page.locator("#source-owner").click();
  await expect(options("source-owner")).toHaveText([
    "reepoithe taxonomy repository", "testeryou", "alicehas a fork", "bobhas a fork"]);
  // typing narrows them; Enter takes the first, and fills in its fork and default branch
  await page.locator("#source-owner").fill("al");
  await expect(options("source-owner")).toHaveText(["alicehas a fork"]);
  await page.locator("#source-owner").press("Enter");
  await expect(page.locator("#source-repo")).toHaveValue("OB-Taxonomy");
  await expect(page.locator("#source-ref")).toHaveValue("dev");
  // refs: the default branch first, the other branches, then tags
  await page.locator("#source-ref").click();
  await expect(options("source-ref")).toHaveText(["devdefault branch", "feature/unitsbranch", "v1.0tag"]);
  await options("source-ref").nth(1).click();
  await expect(page.locator("#source-ref")).toHaveValue("feature/units");
  await expect(options("source-ref")).toHaveCount(0);
  // forks are asked for once, however often the fields are entered
  await page.locator("#source-owner").click();
  await page.locator("#source-repo").click();
  expect(sent("GET", "/forks").length).toBe(1);
  // Open goes to the branch's URL
  await page.locator("#source-repo").press("Enter");
  await page.waitForURL("/gh/alice/OB-Taxonomy/tree/feature/units");
});

test("a link to a branch pasted into a field fills all three", async () => {
  await page.goto("/");
  await page.locator("#source-repo").fill("https://github.com/bob/Orange-Button-Taxonomy/tree/fix/units");
  await expect(page.locator("#source-owner")).toHaveValue("bob");
  await expect(page.locator("#source-repo")).toHaveValue("Orange-Button-Taxonomy");
  await expect(page.locator("#source-ref")).toHaveValue("fix/units");
});

test("the + after the tabs goes to the start screen", async () => {
  await page.goto("/bundled");
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  await page.locator("#workspace-tabs").getByRole("link", { name: "Open a taxonomy" }).click();
  await page.waitForURL(u => u.pathname === "/");
  await page.locator("#source-owner").waitFor();
  // no tab is the open one there
  await expect(page.locator("#workspace-tabs [aria-current=page]")).toHaveCount(0);
});

test("a branch holding only the JSON from before the YAML conversion says so", async () => {
  await page.goto(`/gh/${repo}/tree/legacy`);
  await page.getByText(`Could not open legacy: ${repo} holds only Master-OB-OpenAPI.json, which is not in the form the editor reads`, { exact: false }).waitFor();
  await page.getByText("Open the bundled file and save it to GitHub to add Master-OB-OpenAPI.yaml beside it.", { exact: false }).waitFor();
});

test("no page errors", () => expect(errors).toEqual([]));
