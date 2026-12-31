// Answers the editor cannot read are said so, where what was asked for would show, and never
// shown as empty. GitHub is a fake whose pull request loses its title when told to.
import { test, expect } from "@playwright/test";
import fs from "node:fs";

test.describe.configure({ mode: "serial" });

const repo = "reepoi/Orange-Button-Taxonomy";
const bundled = fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8");
const fake = { title: null, login: 5, reviews: 0 };
const errors = [];
let page;

function gitHub(route) {
  const req = route.request();
  const path = new URL(req.url()).pathname;
  const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "*" };
  const answer = body => route.fulfill({
    status: 200, headers: cors, contentType: typeof body === "string" ? "text/plain" : "application/json",
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
  if (req.method() === "OPTIONS") return route.fulfill({ status: 204, headers: cors });
  if (path === "/user") return answer({ login: fake.login, name: "" });
  if (path === `/repos/${repo}`) return answer({ default_branch: "main", permissions: { push: true } });
  if (path.includes("/contents/")) return answer(bundled);
  if (path.includes("/compare/")) return answer({ merge_base_commit: { sha: "base-sha" } });
  if (path.endsWith("/pulls")) return answer([]);
  if (path.endsWith("/reviews")) { fake.reviews++; fake.title = null; return answer({ id: 1 }); }
  if (path.endsWith("/pulls/9")) {
    return answer({
      number: 9, title: fake.title, html_url: "", user: { login: "bob" }, state: "open", merged: false, draft: false,
      mergeable: true, mergeable_state: "clean", base: { ref: "main" },
      head: { ref: "units", sha: "head-sha", label: "bob:units", repo: { full_name: "bob/Orange-Button-Taxonomy" } },
    });
  }
  return route.fulfill({ status: 500, headers: cors, body: JSON.stringify({ message: `the fake has no ${path}` }) });
}

test.beforeAll(async ({ browser, baseURL }) => {
  page = await browser.newPage({ baseURL });
  page.setDefaultTimeout(8000);
  page.on("pageerror", e => errors.push(e.message));
  await page.route("https://api.github.com/**", gitHub);
});

test.afterAll(async () => {
  await page?.context().close();
});

test("a pull request that cannot be read does not open as a plain file", async () => {
  await page.goto(`/gh/${repo}/pull/9`);
  await expect(page.getByRole("alert")).toContainText("could not read the answer (pull.title: Expecting a STRING)");
  fake.title = "Add units";
  await page.getByRole("button", { name: "Try again" }).click();
  await expect(page.locator("#pull-bar")).toContainText("Add units");
});

test("a sign-in that cannot be read is refused in its dialog", async () => {
  await page.getByRole("button", { name: "Sign in to GitHub" }).click();
  await page.locator("#github-token").fill("good-token");
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page.getByRole("dialog")).toContainText("could not read the answer (login: Expecting a STRING)");
  fake.login = "tester";
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
});

test("a review made whose answer cannot be read is not offered again", async () => {
  await page.locator("#pull-bar").getByRole("button", { name: "Approve…" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Approve" }).click();
  await expect(page.getByText("GitHub did what was asked")).toContainText("title: Expecting a STRING");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  expect(fake.reviews).toBe(1);
});

test("no page errors", () => expect(errors).toEqual([]));
