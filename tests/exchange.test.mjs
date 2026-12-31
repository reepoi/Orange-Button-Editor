// The sign-in's token exchange (auth/exchange.cljs), with a fake GitHub
import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import { handle } from "../out/exchange.mjs";

let github, asked, logged;
beforeEach(() => { github = {}; asked = []; logged = []; });

const deps = {
  "client-id": "app",
  secret: async () => "the-secret",
  log: line => logged.push(line),
  fetch: async (url, init) => {
    asked.push({ url, body: JSON.parse(init.body) });
    if (github instanceof Error) throw github;
    return new Response(typeof github === "string" ? github : JSON.stringify(github), { status: 200 });
  },
};

async function post(path, { body, cookies, method = "POST", site = "same-origin", base64 = false } = {}) {
  const text = body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body);
  const r = await handle(deps, {
    rawPath: path,
    headers: site ? { "sec-fetch-site": site } : {},
    cookies,
    body: base64 ? Buffer.from(text).toString("base64") : text,
    isBase64Encoded: base64,
    requestContext: { http: { method } },
  });
  assert.equal(r.headers["Cache-Control"], "no-store");
  return { status: r.statusCode, body: JSON.parse(r.body), cookies: r.cookies };
}

const pair = { access_token: "gho_new", expires_in: 28800, refresh_token: "ghr/new=", token_type: "bearer" };
const attributes = "HttpOnly; Secure; SameSite=Strict; Path=/auth";
const kept = [`ob-editor-refresh=ghr%2Fnew%3D; ${attributes}`];
const cleared = [`ob-editor-refresh=; ${attributes}; Max-Age=0`];

test("a code becomes a token for the page and a cookie no script can read", async () => {
  github = pair;
  for (const base64 of [false, true]) {
    const r = await post("/auth/token", { body: { code: "c", verifier: "v" }, base64 });
    assert.deepEqual(r, { status: 200, body: { token: "gho_new", expiresIn: 28800 }, cookies: kept });
  }
  assert.deepEqual(asked[0], {
    url: "https://github.com/login/oauth/access_token",
    body: { client_id: "app", client_secret: "the-secret", code: "c", code_verifier: "v" },
  });
});

test("a code GitHub no longer accepts", async () => {
  github = { error: "bad_verification_code", error_description: "d" };
  const r = await post("/auth/token", { body: { code: "c", verifier: "v" } });
  assert.deepEqual([r.status, r.body.error, r.cookies], [400, "expired", []]);
});

test("an incomplete request never reaches GitHub", async () => {
  for (const body of [undefined, "", "null", "3", "{", {}, { code: "c" }, { code: "c", verifier: "" }, { code: {}, verifier: "v" }, { code: "x".repeat(2000), verifier: "v" }])
    assert.equal((await post("/auth/token", { body })).status, 400);
  assert.equal(asked.length, 0);
});

test("the cookie is traded for a new token and a new cookie", async () => {
  github = pair;
  const r = await post("/auth/refresh", { cookies: ["other=1", "ob-editor-refresh=ghr%2Fold%3D"] });
  assert.deepEqual(r, { status: 200, body: { token: "gho_new", expiresIn: 28800 }, cookies: kept });
  assert.deepEqual(asked[0].body, { client_id: "app", client_secret: "the-secret", grant_type: "refresh_token", refresh_token: "ghr/old=" });
});

test("no cookie, no refresh", async () => {
  for (const cookies of [undefined, [], ["ob-editor-refresh="]])
    assert.equal((await post("/auth/refresh", { cookies })).status, 401);
  assert.equal(asked.length, 0);
});

test("only a refused refresh token ends the sign-in", async () => {
  const cookies = ["ob-editor-refresh=old"];
  github = { error: "bad_refresh_token" };
  let r = await post("/auth/refresh", { cookies });
  assert.deepEqual([r.status, r.cookies], [401, cleared]);
  for (github of [{ error: "incorrect_client_credentials" }, new TypeError("fetch failed"), "<html>", {}]) {
    r = await post("/auth/refresh", { cookies });
    assert.deepEqual([r.status, r.cookies], [502, []]);
  }
});

test("signing out clears the cookie", async () => {
  const r = await post("/auth/signout", { cookies: ["ob-editor-refresh=old"] });
  assert.deepEqual(r, { status: 200, body: {}, cookies: cleared });
});

test("only the editor's own pages, only POST, only these three paths", async () => {
  github = pair;
  const body = { code: "c", verifier: "v" };
  for (const site of ["same-site", "cross-site", "none", null])
    for (const path of ["/auth/token", "/auth/refresh", "/auth/signout"])
      assert.equal((await post(path, { site, body, cookies: ["ob-editor-refresh=old"] })).status, 403);
  assert.equal((await post("/auth/token", { method: "GET" })).status, 405);
  for (const path of ["/", "/auth/other", "/auth", "/toString"]) assert.equal((await post(path)).status, 404);
  assert.equal(asked.length, 0);
});

test("nothing secret is logged", async () => {
  const secrets = /the-secret|gho_|ghr_|sesame/;
  for (github of [{ error: "redirect_uri_mismatch" }, new Error("the-secret gho_x"), "<html>"]) {
    await post("/auth/token", { body: { code: "sesame", verifier: "sesame" } });
    await post("/auth/refresh", { cookies: ["ob-editor-refresh=ghr_old"] });
  }
  assert.equal(logged.length, 6);
  for (const line of logged) assert.doesNotMatch(line, secrets);
});
