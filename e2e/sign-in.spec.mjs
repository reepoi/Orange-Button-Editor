// Signing in with GitHub (design doc, Deployment): the popup, renewing the token, and the
// sign-in that the browser's tabs share. GitHub and the function in auth/ are fakes.
import crypto from "node:crypto";
import { expect, test } from "@playwright/test";

// what GitHub takes for a valid token; a renewal makes the next one and ends this one
let gh;
const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*" };
const json = (route, status, body) => route.fulfill({ status, headers: CORS, json: body });
const token = () => `token-${gh.n}`;

// each test fails on any error in its pages, popups too
const errors = [];
test.beforeEach(({ context }) => { context.on("weberror", e => errors.push(e.error().message)); });
test.afterEach(() => expect(errors.splice(0)).toEqual([]));

test.beforeEach(async ({ context }) => {
  gh = { n: 0, owners: {}, login: "tester", cookie: false, expiresIn: 28800, authorize: null, auth: [], deny: false };
  await context.route("https://github.com/login/oauth/authorize?*", route => {
    gh.authorize = new URL(route.request().url()).searchParams;
    const back = new URL(gh.authorize.get("redirect_uri"));
    back.search = new URLSearchParams({ state: gh.authorize.get("state"), ...(gh.deny ? { error: "access_denied" } : { code: "the-code" }) });
    return route.fulfill({ status: 302, headers: { location: back.href } });
  });
  await context.route(/\/auth\/(token|refresh|signout)$/, async route => {
    const req = route.request();
    const path = new URL(req.url()).pathname;
    const body = req.postDataJSON();
    gh.auth.push(path);
    // CloudFront turns the request away without the right one
    expect(req.headers()["x-amz-content-sha256"]).toBe(crypto.createHash("sha256").update(req.postData()).digest("hex"));
    if (path === "/auth/signout") { gh.cookie = false; return json(route, 200, {}); }
    if (path === "/auth/token") {
      expect(body.code).toBe("the-code");
      expect(crypto.createHash("sha256").update(body.verifier).digest("base64url")).toBe(gh.authorize.get("code_challenge"));
    } else if (!gh.cookie) return json(route, 401, { error: "signed_out", message: "The GitHub sign-in has ended. Sign in again." });
    // the cookie is of the account that signed in, which a renewal keeps
    if (path === "/auth/token") gh.cookie = gh.login;
    gh.owners[`token-${++gh.n}`] = gh.cookie;
    return json(route, 200, { token: token(), expiresIn: gh.expiresIn });
  });
  await context.route("https://api.github.com/**", route => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fulfill({ status: 204, headers: CORS });
    const sent = req.headers().authorization;
    if (sent && sent !== `Bearer ${token()}`) return json(route, 401, { message: "Bad credentials" });
    const path = new URL(req.url()).pathname;
    if (path === "/user") return json(route, 200, { login: gh.owners[sent?.replace("Bearer ", "")], name: "Test Er" });
    return json(route, 200, []);
  });
});

const who = page => page.locator("#signed-in-as");
const out = page => page.getByRole("button", { name: "Sign in to GitHub" });

async function open(page) {
  await page.goto("/bundled");
  await page.getByText(/^[0-9]+ schemas$/).waitFor();
}

async function signIn(page) {
  await out(page).click();
  const popup = page.waitForEvent("popup");
  await page.getByRole("button", { name: "Continue with GitHub" }).click();
  await popup;
  await expect(who(page)).toHaveText(`@${gh.login}`);
}

test("a popup signs in, and closes", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect.poll(() => context.pages().length).toBe(1);
  expect(Object.fromEntries(gh.authorize)).toMatchObject({ scope: "public_repo", code_challenge_method: "S256", redirect_uri: new URL("/auth/callback", page.url()).href });
  // no token where it would outlive the browser
  expect(await page.evaluate(() => JSON.stringify(localStorage))).not.toContain("token-");
  await page.reload();
  await expect(who(page)).toHaveText("@tester");
  expect(gh.auth).toEqual(["/auth/token"]);
});

test("cancelled on GitHub, it says so and can be tried again", async ({ page }) => {
  gh.deny = true;
  await open(page);
  await out(page).click();
  await page.getByRole("button", { name: "Continue with GitHub" }).click();
  await expect(page.getByRole("dialog")).toContainText("The sign-in was cancelled on GitHub.");
  gh.deny = false;
  await page.getByRole("button", { name: "Continue with GitHub" }).click();
  await expect(who(page)).toHaveText("@tester");
});

test("a popup closed before it is done can be opened again", async ({ page, context }) => {
  await context.route("https://github.com/login/oauth/authorize?*", route => route.fulfill({ contentType: "text/html", body: "Password?" }), { times: 1 });
  await open(page);
  await out(page).click();
  const popup = page.waitForEvent("popup");
  await page.getByRole("button", { name: "Continue with GitHub" }).click();
  await (await popup).getByText("Password?").waitFor();
  await (await popup).close();
  await expect(page.getByRole("dialog")).toContainText("Waiting for GitHub…");
  await page.getByRole("button", { name: "Continue with GitHub" }).click();
  await expect(who(page)).toHaveText("@tester");
});

test("a callback this tab did not ask for is ignored", async ({ page, context }) => {
  await open(page);
  const other = await context.newPage();
  await other.goto("/auth/callback?code=the-code&state=made-up");
  await page.waitForTimeout(500);
  await expect(out(page)).toBeVisible();
  expect(gh.auth).toEqual([]);
});

test("a token GitHub no longer takes is renewed, once for all tabs", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  const other = await context.newPage();
  await open(other);
  // a new tab is signed in by the one that is open
  await expect(who(other)).toHaveText("@tester");
  expect(gh.auth).toEqual(["/auth/token"]);
  gh.n++; // ended early
  await Promise.all([page.goto("/"), other.goto("/")]); // the start page lists pull requests and forks
  await expect.poll(() => gh.auth.length).toBe(2);
  await page.waitForTimeout(1000);
  expect(gh.auth).toEqual(["/auth/token", "/auth/refresh"]);
  for (const p of [page, other]) {
    await expect(who(p)).toHaveText("@tester");
    expect(await p.evaluate(() => JSON.parse(sessionStorage.getItem("ob-editor.session")).token)).toBe(token());
  }
});

test("a token about to expire is renewed before it is used", async ({ page }) => {
  gh.expiresIn = 60;
  await open(page);
  await signIn(page);
  gh.expiresIn = 28800;
  await page.goto("/");
  await expect.poll(() => gh.auth).toEqual(["/auth/token", "/auth/refresh"]);
  await expect(who(page)).toHaveText("@tester");
});

test("a token about to expire is still used when it cannot be renewed", async ({ page, context }) => {
  gh.expiresIn = 200;
  await open(page);
  await signIn(page);
  await context.route(/\/auth\/refresh$/, route => json(route, 502, { error: "unavailable", message: "Sign-in is not working right now." }));
  const listed = page.waitForRequest(r => /\/pulls\?/.test(r.url()) && r.method() === "GET");
  await page.goto("/");
  expect((await (await listed).allHeaders()).authorization).toBe(`Bearer ${token()}`);
  await expect(page.locator("#open-pulls")).not.toContainText("Could not");
  await expect(who(page)).toHaveText("@tester");
});

test("a new tab signs in from the cookie when no other is open", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  await page.close();
  const next = await context.newPage();
  await open(next);
  await expect(who(next)).toHaveText("@tester");
  expect(gh.auth).toEqual(["/auth/token", "/auth/refresh"]);
});

test("signing out signs out every tab, and a new one", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  const other = await context.newPage();
  await open(other);
  await expect(who(other)).toHaveText("@tester");
  await other.getByRole("button", { name: "Sign out" }).click();
  await expect(out(page)).toBeVisible();
  await expect(out(other)).toBeVisible();
  await expect.poll(() => gh.cookie).toBe(false);
  await page.reload();
  await page.waitForTimeout(500);
  await expect(out(page)).toBeVisible();
  expect(gh.auth).toEqual(["/auth/token", "/auth/signout"]);
});

test("signing out while the token is being renewed stays signed out", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  const other = await context.newPage();
  await open(other);
  await expect(who(other)).toHaveText("@tester");
  let go;
  const held = new Promise(resolve => { go = resolve; });
  await context.route(/\/auth\/refresh$/, async route => { await held; await route.fallback(); });
  gh.n++; // ended early
  const renewal = page.waitForRequest(/\/auth\/refresh$/);
  await page.goto("/");
  await renewal;
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect(out(other)).toBeVisible();
  go();
  await expect.poll(() => gh.auth.at(-1)).toBe("/auth/signout");
  await page.waitForTimeout(300);
  for (const p of [page, other]) await expect(out(p)).toBeVisible();
  expect(gh.cookie).toBe(false);
});

test("signing out while a new tab is joining from the cookie stays signed out", async ({ page, context }) => {
  gh.expiresIn = 60; // so this tab does not share its token, and the new one asks for another
  await open(page);
  await signIn(page);
  gh.expiresIn = 28800;
  let go;
  const held = new Promise(resolve => { go = resolve; });
  await context.route(/\/auth\/refresh$/, async route => { await held; await route.fallback(); });
  const other = await context.newPage();
  const joining = other.waitForRequest(/\/auth\/refresh$/);
  await open(other);
  await joining;
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect(out(page)).toBeVisible();
  go();
  await expect.poll(() => gh.auth.at(-1)).toBe("/auth/signout");
  await page.waitForTimeout(300);
  for (const p of [page, other]) await expect(out(p)).toBeVisible();
  expect(gh.cookie).toBe(false);
});

test("a tab away from the editor while another signs out comes back signed out", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  const other = await context.newPage();
  await open(other);
  await expect(who(other)).toHaveText("@tester");
  await other.goto("about:blank"); // hears nothing there, as during a reload
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect.poll(() => gh.auth.at(-1)).toBe("/auth/signout");
  await open(other);
  await expect(out(other)).toBeVisible();
  expect(await other.evaluate(() => sessionStorage.getItem("ob-editor.session"))).toBe(null);
  await expect(out(page)).toBeVisible();
});

test("a tab away from the editor while another changes accounts comes back as the new one", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  const other = await context.newPage();
  await open(other);
  await expect(who(other)).toHaveText("@tester");
  await other.goto("about:blank");
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect.poll(() => gh.auth.at(-1)).toBe("/auth/signout");
  gh.login = "second";
  await signIn(page);
  await open(other);
  await expect(who(other)).toHaveText("@second");
  expect(await other.evaluate(() => JSON.parse(sessionStorage.getItem("ob-editor.session")).token)).toBe(token());
  // from the tab that is signed in, with no renewal
  expect(gh.auth).toEqual(["/auth/token", "/auth/signout", "/auth/token"]);
});

test("signing in as someone else while a renewal is under way keeps the new account", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  let go;
  const held = new Promise(resolve => { go = resolve; });
  // GitHub has renewed the first account's sign-in, and its answer, with the cookie, is on its way
  await context.route(/\/auth\/refresh$/, async route => { const was = gh.cookie; await held; gh.cookie = was; await route.fallback(); });
  gh.n++; // ended early
  const renewal = page.waitForRequest(/\/auth\/refresh$/);
  await page.goto("/");
  await renewal;
  await page.getByRole("button", { name: "Sign out" }).click();
  gh.login = "second";
  await out(page).click();
  const popup = page.waitForEvent("popup");
  await page.getByRole("button", { name: "Continue with GitHub" }).click();
  await popup;
  await page.waitForTimeout(500);
  go();
  await expect.poll(() => gh.auth.length).toBe(4);
  await expect(who(page)).toHaveText("@second");
  await page.waitForTimeout(300);
  expect(gh.cookie).toBe("second");
});

test("a sign-in that has ended signs out every tab", async ({ page, context }) => {
  await open(page);
  await signIn(page);
  const other = await context.newPage();
  await open(other);
  await expect(who(other)).toHaveText("@tester");
  gh.cookie = false; // revoked on GitHub
  gh.n++;
  await page.goto("/");
  await expect(out(page)).toBeVisible();
  await expect(out(other)).toBeVisible();
});

test("a visitor who never signed in makes no sign-in call", async ({ page }) => {
  await open(page);
  await page.waitForTimeout(600);
  expect(gh.auth).toEqual([]);
});
