// GitHub: signing in with a pasted token, opening a branch, saving to a branch, opening,
// reviewing and merging a pull request. GitHub is a fake answering in the page (page.route),
// so no request leaves the machine; it records what the editor sent. The steps run in order on
// one page, each building on the last.
import { test, expect } from "@playwright/test";
import fs from "node:fs";
import yaml from "../core/node_modules/js-yaml/dist/js-yaml.mjs";

test.describe.configure({ mode: "serial" });

const repo = "reepoi/Orange-Button-Taxonomy";
const mainSha = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678";
const bundled = fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8");
// the repository holds the JSON the YAML was converted from
const json = JSON.stringify(yaml.load(bundled), null, 2);

// a branch still in the format from before the YAML conversion
const legacySha = "0f0e0d0c0b0a09080706050403020100ffeeddcc";
const legacyJson = JSON.stringify({ openapi: "3.0.1", components: { schemas: { ValueNumber: { type: "number" } } } });

const fake = {
  push: true, forkExists: false, takenBranches: new Set(["taken"]), sent: [],
  // branch -> head commit, commit -> the YAML it holds; bob's pull request holds the bundled file
  heads: {}, files: { "bob-head": bundled }, blobs: {}, trees: {}, commits: 0,
  pulls: {}, moved: false, refuseMerge: false,
};
let page;
const errors = [];

function answer(route, status, body) {
  return route.fulfill({
    status,
    headers: { "Access-Control-Allow-Origin": "*", "Content-Type": typeof body === "string" ? "text/plain" : "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

// a pull request as GitHub answers it
function pullOf(n) {
  const p = fake.pulls[n];
  return {
    number: n, title: p.title, html_url: `https://github.com/${repo}/pull/${n}`, user: { login: p.author },
    state: p.merged ? "closed" : "open", merged: !!p.merged, draft: false,
    mergeable: p.mergeable, mergeable_state: p.mergeable ? "clean" : "dirty",
    base: { ref: "main", sha: mainSha },
    head: { ref: p.branch, sha: fake.heads[p.branch] ?? p.sha, label: `${p.headRepo.split("/")[0]}:${p.branch}`, repo: { full_name: p.headRepo } },
  };
}

async function gitHub(route) {
  const req = route.request();
  const url = new URL(req.url());
  const path = decodeURIComponent(url.pathname);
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
  if (method === "GET" && path === `${R}/branches/main`) return answer(route, 200, { name: "main", commit: { sha: mainSha } });
  if (method === "GET" && path.match(/^\/repos\/[^/]+\/[^/]+\/branches\/.+/)) return answer(route, 404, { message: "Branch not found" });
  if (method === "GET" && path === `${R}/commits/legacy`) return answer(route, 200, legacySha);
  const contents = path.match(/^\/repos\/[^/]+\/[^/]+\/contents\/(.+)$/);
  if (method === "GET" && contents) {
    const ref = url.searchParams.get("ref");
    if (contents[1] === "Master-OB-OpenAPI.yaml") {
      return fake.files[ref] ? answer(route, 200, fake.files[ref]) : answer(route, 404, { message: "Not Found" });
    }
    if (ref === legacySha) return answer(route, 200, legacyJson);
    if (ref === mainSha) return answer(route, 200, json);
    return answer(route, 404, { message: "Not Found" });
  }
  if (method === "GET" && path === R) return answer(route, 200, { full_name: repo, default_branch: "main", permissions: { push: fake.push } });
  if (method === "GET" && path === "/repos/tester/Orange-Button-Taxonomy") {
    return fake.forkExists
      ? answer(route, 200, { full_name: "tester/Orange-Button-Taxonomy", parent: { full_name: repo }, permissions: { push: true } })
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
  if (method === "GET" && path.startsWith(`${R}/compare/`)) return answer(route, 200, { merge_base_commit: { sha: mainSha } });
  const git = path.match(/^\/repos\/([^/]+\/[^/]+)\/git\/(\w+)(?:\/(.+))?$/);
  if (git) {
    const [, , kind, rest] = git;
    if (method === "GET" && kind === "commits") return answer(route, 200, { sha: rest, tree: { sha: "base-tree" } });
    if (kind === "blobs") {
      if (fake.readOnly) return answer(route, 403, { message: "Resource not accessible by personal access token" });
      const sha = `blob-${Object.keys(fake.blobs).length + 1}`;
      fake.blobs[sha] = body.content;
      return answer(route, 201, { sha });
    }
    if (kind === "trees") {
      const sha = `tree-${Object.keys(fake.trees).length + 1}`;
      fake.trees[sha] = fake.blobs[body.tree[0].sha];
      return answer(route, 201, { sha });
    }
    if (kind === "commits") {
      const sha = `commit-${++fake.commits}`;
      fake.files[sha] = fake.trees[body.tree];
      return answer(route, 201, { sha });
    }
    if (kind === "refs" && method === "POST") {
      const name = body.ref.replace("refs/heads/", "");
      if (fake.takenBranches.has(name)) return answer(route, 422, { message: "Reference already exists" });
      fake.heads[name] = body.sha;
      return answer(route, 201, { ref: body.ref });
    }
    if (kind === "refs" && method === "PATCH") {
      const name = rest.replace(/^heads\//, "");
      if (fake.moved) return answer(route, 422, { message: "Update is not a fast forward" });
      fake.heads[name] = body.sha;
      return answer(route, 200, { ref: `refs/heads/${name}` });
    }
  }
  if (method === "GET" && path === `${R}/pulls`) {
    return answer(route, 200, Object.keys(fake.pulls).filter(n => !fake.pulls[n].merged).map(n => pullOf(Number(n))).reverse());
  }
  if (method === "POST" && path === `${R}/pulls`) {
    const n = 7 + Object.keys(fake.pulls).filter(k => k < 9).length;
    const [owner, branch] = body.head.includes(":") ? body.head.split(":") : [repo.split("/")[0], body.head];
    fake.pulls[n] = { title: body.title, author: "tester", branch, headRepo: `${owner}/Orange-Button-Taxonomy`, mergeable: true };
    return answer(route, 201, pullOf(n));
  }
  const pull = path.match(new RegExp(`^${R}/pulls/(\\d+)(/\\w+)?$`));
  if (pull) {
    const n = Number(pull[1]);
    if (!fake.pulls[n]) return answer(route, 404, { message: "Not Found" });
    if (method === "GET" && !pull[2]) return answer(route, 200, pullOf(n));
    if (method === "POST" && pull[2] === "/reviews") return answer(route, 200, { id: 1, state: body.event });
    if (method === "PUT" && pull[2] === "/merge") {
      if (fake.refuseMerge) return answer(route, 405, { message: "Required status check \"round-trip\" is expected." });
      fake.pulls[n].merged = true;
      return answer(route, 200, { merged: true });
    }
  }
  return answer(route, 500, { message: `the fake has no ${method} ${path}` });
}

const sent = (method, pathPart) => fake.sent.filter(s => s.method === method && s.path.includes(pathPart));

fake.pulls[9] = { title: "Add units", author: "bob", branch: "units", headRepo: "bob/Orange-Button-Taxonomy", sha: "bob-head", mergeable: false };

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
  // main is a branch, whose commit GitHub names; the YAML was tried first, both at the commit, without a token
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
  await expect(page.getByRole("dialog")).toContainText("for this browser tab only: it is gone when you close the tab or sign out.");
  await page.locator("#github-token").fill("wrong-token");
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByText("GitHub did not accept the token.", { exact: false }).waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
});

test("no Save before there are changes; Save asks to sign in first, then for a new branch and a message", async () => {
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
  await expect(page.locator("#save-branch")).toHaveValue(/^taxonomy-edits-\d{8}-\d{4}$/);
  // main of the taxonomy repository changes only through pull requests: no committing to it
  await expect(page.locator("#save-onto")).toHaveCount(0);
});

test("a branch that exists is refused", async () => {
  await page.locator("#save-branch").fill("taken");
  await page.locator("#save-message").fill("Describe ACInput");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText(`A branch named taken already exists in ${repo}. Choose another name.`).waitFor();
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
  fake.readOnly = false;
});

test("Save commits the YAML on a new branch from the workspace's commit, opens no pull request, and the workspace becomes the branch", async () => {
  fake.sent = [];
  // the fake numbers what is made from here
  Object.assign(fake, { blobs: {}, trees: {}, commits: 0 });
  await page.locator("#save-branch").fill("describe-acinput");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.locator("#saved-branch-link")).toHaveText("describe-acinput");
  await expect(page.locator("#saved-branch-link")).toHaveAttribute("href", `https://github.com/${repo}/tree/describe-acinput`);
  await page.getByText("No pull request is open for it yet.").waitFor();
  // every call carried the token
  expect(fake.sent.every(s => s.auth === "Bearer good-token")).toBe(true);
  // the YAML, as Export writes it, with the change, beside the JSON
  const [blob] = sent("POST", "/git/blobs");
  expect(blob.body.encoding).toBe("utf-8");
  expect(blob.body.content.startsWith("openapi: 3.2.1\n")).toBe(true);
  expect(blob.body.content).toContain("    ACInput:\n      description: Saved from a test.\n");
  const [tree] = sent("POST", "/git/trees");
  expect(tree.body).toEqual({ base_tree: "base-tree", tree: [{ path: "Master-OB-OpenAPI.yaml", mode: "100644", type: "blob", sha: "blob-1" }] });
  // on the commit the workspace was opened from
  expect(sent("GET", "/git/commits/")[0].path).toBe(`/repos/${repo}/git/commits/${mainSha}`);
  const [commit] = sent("POST", "/git/commits");
  expect(commit.body).toEqual({ message: "Describe ACInput", tree: "tree-1", parents: [mainSha] });
  // with write access the branch is in the repository itself
  expect(sent("POST", "/git/refs")[0].body).toEqual({ ref: "refs/heads/describe-acinput", sha: "commit-1" });
  expect(sent("POST", "/pulls")).toEqual([]);
  // the workspace is the branch now, with nothing left to save
  await page.waitForURL(u => u.pathname === `/gh/${repo}/tree/describe-acinput`);
  await expect(page.locator("#workspace-tabs").getByRole("link", { name: "describe-acinput", exact: true })).toHaveAttribute("aria-current", "page");
  await page.getByRole("button", { name: "Done" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Save to GitHub…" })).toHaveCount(0);
  await expect(page.getByText("Changes (", { exact: false })).toHaveCount(0);
});

test("a pull request is opened from the branch on request, its description the change log since main", async () => {
  fake.sent = [];
  await page.getByRole("button", { name: "Open a pull request…" }).click();
  await expect(page.locator("#pull-title")).toHaveValue("Update the taxonomy");
  await page.locator("#pull-title").fill("Describe ACInput");
  await page.getByRole("button", { name: "Open pull request" }).click();
  await page.waitForURL(u => u.pathname === `/gh/${repo}/pull/7`);
  const [pull] = sent("POST", "/pulls");
  expect(pull.body.head).toBe("describe-acinput");
  expect(pull.body.base).toBe("main");
  expect(pull.body.title).toBe("Describe ACInput");
  expect(pull.body.body).toContain("## Changes\n\n- ");
  expect(pull.body.body).toContain("ACInput");
  expect(sent("GET", "/compare/")[0].path).toBe(`/repos/${repo}/compare/main...describe-acinput`);
  // the bar, and the tab titled with the number
  const bar = page.locator("#pull-bar");
  await expect(bar).toContainText("open");
  await expect(bar).toContainText("#7 Describe ACInput");
  await expect(bar).toContainText("@tester · describe-acinput → main");
  await expect(page.locator("#workspace-tabs").getByRole("link", { name: "#7", exact: true })).toHaveAttribute("aria-current", "page");
  // one's own pull request is not reviewed here
  await expect(bar.getByRole("button", { name: "Approve…" })).toHaveCount(0);
  // its changes are counted from main, though nothing is left to save
  await page.getByText("Changes (1)").waitFor();
  await expect(page.getByRole("button", { name: "Save to GitHub…" })).toHaveCount(0);
});

test("edits in a pull request's workspace are committed onto its branch", async () => {
  fake.sent = [];
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Usage tips").fill("Tips from a test.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByRole("button", { name: "Done" }).click();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  // the branch it is on is the choice at first
  await expect(page.locator("#save-onto").getByRole("radio", { name: `Commit to describe-acinput in ${repo}` })).toBeChecked();
  await expect(page.locator("#save-branch")).toHaveCount(0);
  await page.locator("#save-message").fill("Add usage tips");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText("Pull request #7 has the commit.").waitFor();
  const [commit] = sent("POST", "/git/commits");
  expect(commit.body.parents).toEqual(["commit-1"]);
  const [ref] = sent("PATCH", "/git/refs/");
  expect(ref.path).toBe(`/repos/${repo}/git/refs/heads/describe-acinput`);
  expect(ref.body).toEqual({ sha: "commit-2", force: false });
  expect(sent("POST", "/git/refs")).toEqual([]);
  await page.getByRole("button", { name: "Done" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page).toHaveURL(new RegExp(`/gh/${repo}/pull/7`));
  await page.getByText("Changes (2)").waitFor();
});

test("a branch that moved on since is not overwritten", async () => {
  fake.moved = true;
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Usage tips").fill("Tips changed again.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByRole("button", { name: "Done" }).click();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText(`describe-acinput in ${repo} has commits this workspace does not have.`, { exact: false }).waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
  fake.moved = false;
  await page.getByText("Undo (", { exact: false }).click();
  await expect(page.getByRole("button", { name: "Save to GitHub…" })).toHaveCount(0);
});

test("merging: GitHub's refusal is shown, then it merges the commit open here", async () => {
  fake.refuseMerge = true;
  fake.sent = [];
  await page.locator("#pull-bar").getByRole("button", { name: "Merge…" }).click();
  await page.getByRole("dialog").getByText("It merges commit-, the commit open here, into main.", { exact: false }).waitFor();
  await page.getByRole("button", { name: "Merge", exact: true }).click();
  await page.getByText(`GitHub would not merge it: Required status check "round-trip" is expected.`).waitFor();
  fake.refuseMerge = false;
  await page.getByRole("button", { name: "Merge", exact: true }).click();
  await expect(page.locator("#pull-bar")).toContainText("merged");
  const merges = sent("PUT", "/merge");
  expect(merges.at(-1).body).toEqual({ sha: "commit-2", merge_method: "merge" });
  await expect(page.locator("#pull-bar").getByRole("button", { name: "Merge…" })).toHaveCount(0);
});

test("the start screen lists the open pull requests, and one opens with its changes since its base", async () => {
  fake.sent = [];
  await page.locator("#workspace-tabs").getByRole("link", { name: "Open a taxonomy" }).click();
  const list = page.locator("#open-pulls");
  await expect(list.getByRole("link")).toHaveText(["#9Add units@bob · bob:units"]);
  await list.getByRole("link", { name: /Add units/ }).click();
  await page.waitForURL(u => u.pathname === `/gh/${repo}/pull/9`);
  // the head, read at its commit, and the base where its branch left main
  await page.getByText(`Opened from Master-OB-OpenAPI.yaml in ${repo} at pull request #9 (bob-hea). Changes are counted from where its branch left the base.`).waitFor();
  expect(sent("GET", "/compare/")[0].path).toBe(`/repos/${repo}/compare/main...bob-head`);
  const bar = page.locator("#pull-bar");
  await expect(bar).toContainText("@bob · bob:units → main");
  await expect(bar.locator("#pull-standing")).toHaveText("It conflicts with main.");
  await expect(bar.getByRole("button", { name: "Merge…" })).toHaveCount(0);
});

test("a review asks for a comment when it requests changes, and is of the commit on screen", async () => {
  fake.sent = [];
  await page.locator("#pull-bar").getByRole("button", { name: "Request changes…" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Request changes" }).click();
  await page.getByText("Say what should change.").waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
  await page.locator("#pull-bar").getByRole("button", { name: "Approve…" }).click();
  await page.locator("#review-body").fill("Looks right.");
  // bob pushes a commit the reviewer has not seen
  fake.pulls[9].sha = "bob-newer";
  await page.getByRole("dialog").getByRole("button", { name: "Approve" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  const [review] = sent("POST", "/reviews");
  expect(review.path).toBe(`/repos/${repo}/pulls/9/reviews`);
  expect(review.body).toEqual({ event: "APPROVE", body: "Looks right.", commit_id: "bob-head" });
  fake.pulls[9].sha = "bob-head";
});

test("on someone else's pull request edits go to a new branch, and the workspace becomes it", async () => {
  fake.sent = [];
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("A reviewer's idea.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByRole("button", { name: "Done" }).click();
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  // bob's branch is not offered
  await expect(page.locator("#save-onto")).toHaveCount(0);
  await page.locator("#save-branch").fill("units-idea");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText("No pull request is open for it yet.").waitFor();
  expect(sent("PATCH", "/git/refs/")).toEqual([]);
  expect(sent("POST", "/git/refs")[0].body.ref).toBe("refs/heads/units-idea");
  // it starts from the pull request's head
  expect(sent("POST", "/git/commits")[0].body.parents).toEqual(["bob-head"]);
  await page.getByRole("dialog").getByRole("button", { name: "Done" }).click();
  await page.waitForURL(u => u.pathname === `/gh/${repo}/tree/units-idea`);
  await expect(page.locator("#workspace-tabs").getByRole("link", { name: "units-idea", exact: true })).toHaveAttribute("aria-current", "page");
  await expect(page.locator("#pull-bar")).toHaveCount(0);
  // its changes are counted from the commit, as any branch's are
  await expect(page.getByText("Changes (", { exact: false })).toHaveCount(0);
  // the save dialog, which offers the same button, may still be closing
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Open a pull request…" })).toBeVisible();
});

test("a link to a pull request pasted into a field opens it", async () => {
  await page.goto("/");
  await page.locator("#source-ref").fill(`https://github.com/${repo}/pull/9`);
  await page.waitForURL(u => u.pathname === `/gh/${repo}/pull/9`);
  await page.locator("#pull-bar").waitFor();
});

test("without write access the editor makes a fork, saves there, and the pull request comes from it", async () => {
  await page.goto(`/gh/${repo}/tree/main`);
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
  // still signed in from before the page load
  await page.locator("#signed-in-as").getByText("@tester").waitFor();
  await page.locator("#schema-list").getByText("ACInput", { exact: true }).click();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("From a fork.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByRole("button", { name: "Done" }).click();
  fake.push = false;
  fake.sent = [];
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.locator("#save-branch").fill("from-a-fork");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByText("No pull request is open for it yet.").waitFor({ timeout: 15000 });
  expect(sent("POST", "/forks").map(s => s.path)).toEqual([`/repos/${repo}/forks`]);
  expect(sent("POST", "/git/refs")[0].path).toBe("/repos/tester/Orange-Button-Taxonomy/git/refs");
  await page.waitForURL(u => u.pathname === "/gh/tester/Orange-Button-Taxonomy/tree/from-a-fork");
  // the saved dialog offers the next step
  await page.getByRole("dialog").getByRole("button", { name: "Open a pull request…" }).click();
  await page.getByRole("button", { name: "Open pull request" }).click();
  await page.waitForURL(u => u.pathname === `/gh/${repo}/pull/8`);
  const [pull] = sent("POST", "/pulls");
  expect(pull.path).toBe(`/repos/${repo}/pulls`);
  expect(pull.body.head).toBe("tester:from-a-fork");
  expect(sent("GET", "/compare/")[0].path).toBe(`/repos/${repo}/compare/main...tester:from-a-fork`);
  await expect(page.locator("#pull-bar")).toContainText("@tester · tester:from-a-fork → main");
  fake.push = true;
});

test("Sign out forgets the token", async () => {
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("After signing out.");
  await page.getByText("Members", { exact: false }).first().click();
  await page.getByRole("button", { name: "Done" }).click();
  fake.sent = [];
  await page.getByRole("button", { name: "Save to GitHub…" }).click();
  await page.getByRole("dialog").getByText("Sign in to GitHub", { exact: true }).waitFor();
  await page.getByRole("button", { name: "Cancel" }).click();
  expect(fake.sent).toEqual([]);
});

test("a reload reopens the branch from its URL, still signed out after Sign out", async () => {
  fake.sent = [];
  await page.goto(`/gh/${repo}/tree/main`);
  await page.getByText(`Opened from Master-OB-OpenAPI.json in ${repo} at main (a1b2c3d).`).waitFor();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
  expect(sent("GET", "/contents/").length).toBe(2);
  expect(fake.sent.every(s => !s.auth)).toBe(true);
});

test("a reload keeps the sign-in, and the token goes with GitHub calls", async () => {
  await page.getByRole("button", { name: "Sign in to GitHub" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.locator("#github-token").press("Enter");
  await page.locator("#signed-in-as").getByText("@tester").waitFor();
  fake.sent = [];
  await page.reload();
  await page.getByText(`Opened from Master-OB-OpenAPI.json in ${repo} at main (a1b2c3d).`).waitFor();
  await page.locator("#signed-in-as").getByText("@tester").waitFor();
  expect(sent("GET", "/contents/").every(s => s.auth === "Bearer good-token")).toBe(true);
  // signing out again, for the steps after
  await page.getByRole("button", { name: "Sign out" }).click();
  await page.reload();
  await expect(page.getByRole("button", { name: "Sign in to GitHub" })).toBeVisible();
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
