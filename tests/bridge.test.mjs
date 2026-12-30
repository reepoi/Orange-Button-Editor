// The bridge answers every request the app can make. The requests are the shared fixtures, in
// order, each building on the last; the Elm tests check that the app's encoder produces exactly
// these. A request's fields are watched: the bridge must read each one, and none that is not there,
// so a name spelled two ways fails on one side or the other. GitHub is a fake.
import test, { after, before } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { createServer } from "vite";

const root = new URL("..", import.meta.url).pathname;
const taxonomy = fs.readFileSync(`${root}Master-OB-OpenAPI.yaml`, "utf8");
const fixtures = JSON.parse(fs.readFileSync(`${root}tests/fixtures/requests.json`, "utf8"));

const pull = {
  number: 8, title: "Mine", html_url: "", user: { login: "tester" }, state: "open", merged: false, draft: false,
  mergeable: true, mergeable_state: "clean", base: { ref: "main" },
  head: { ref: "units", sha: "units-sha", label: "bob:units", repo: { full_name: "bob/Taxonomy" } },
};

function gitHub(url) {
  const path = decodeURIComponent(url.pathname);
  const at = suffix => path.endsWith(suffix);
  if (path === "/user") return { login: "tester", name: "Test Er" };
  if (/^\/repos\/[^/]+\/[^/]+$/.test(path)) return { default_branch: "main", permissions: { push: true } };
  if (at("/forks") || at("/tags")) return [];
  if (at("/branches")) return [{ name: "main" }];
  if (path.includes("/branches/")) return { commit: { sha: "units-sha" } };
  if (path.includes("/compare/")) return { merge_base_commit: { sha: "main-sha" } };
  if (at("/commits/main")) return "main-sha";
  if (path.includes("/contents/")) return taxonomy;
  if (path.includes("/git/commits/")) return { tree: { sha: "tree" } };
  if (path.includes("/git/")) return { sha: "made" };
  if (/\/pulls\/\d+(\/\w+)?$/.test(path)) return pull;
  return null;
}

let server, bridge, queries;
const delivered = [];

before(async () => {
  globalThis.fetch = async (input, options) => {
    const url = new URL(input, "http://app");
    const body = url.host !== "api.github.com" ? taxonomy
      : url.pathname.endsWith("/pulls") ? (options.method === "POST" ? pull : [pull])
      : gitHub(url);
    assert.notEqual(body, null, `the fake has no ${url}`);
    return new Response(typeof body === "string" ? body : JSON.stringify(body), { status: 200 });
  };
  Object.defineProperty(globalThis, "navigator", { value: { clipboard: { writeText: async text => delivered.push(text) } }, configurable: true });
  globalThis.document = { createElement: () => ({ click() { delivered.push(this.download); } }) };
  URL.createObjectURL = () => "blob:x";
  URL.revokeObjectURL = () => {};
  // through Vite, as in the app: the bridge imports the bundled file's address
  server = await createServer({ root, configFile: false, logLevel: "error", appType: "custom", server: { middlewareMode: true, ws: false, watch: null } });
  bridge = await server.ssrLoadModule("/out/bridge.mjs");
  ({ queries } = await server.ssrLoadModule("/core/out/taxonomy/queries.mjs"));
});

after(() => server?.close());

// a query's own fields are watched too, and those of its filters
function watched(fields) {
  const read = new Set();
  const missing = new Set();
  const parts = fields.query ? [fields.query, ...fields.query.filters ?? []] : [];
  const watch = (object, name) => new Proxy(object, {
    get(target, field) {
      if (typeof field === "string") (field in target ? read : missing).add(name + field);
      return target[field];
    },
  });
  const names = Object.keys(fields);
  parts.forEach((part, i) => names.push(...Object.keys(part).map(f => `query${i}.${f}`)));
  const request = watch(fields.query
    ? { ...fields, query: watch(fields.query.filters
        ? { ...fields.query, filters: fields.query.filters.map((f, i) => watch(f, `query${i + 1}.`)) }
        : fields.query, "query0.") }
    : fields, "");
  return { request, unread: () => names.filter(f => !read.has(f)), missing: () => [...missing] };
}

fixtures.forEach(({ name, request, answer }, id) => {
  test(name, async () => {
    const w = watched(JSON.parse(JSON.stringify({ id, ...request }).replace('"$TAXONOMY"', () => JSON.stringify(taxonomy))));
    const answered = await bridge.handle(w.request);
    assert.equal(answered.tag, answer, answered.error);
    assert.equal(answered.id, id);
    // db is looked up for every request, whether or not it is about a tab
    assert.deepEqual(w.missing().filter(f => f !== "db"), [], "read by the bridge, not sent by the app");
    assert.deepEqual(w.unread(), [], "sent by the app, not read by the bridge");
  });
});

test("the fixtures hold every request the bridge answers", () => {
  const source = fs.readFileSync(`${root}bridge/bridge.cljs`, "utf8");
  const handled = source.slice(source.indexOf("(case (.-tag req)")).matchAll(/^(?: {8}|.*\(case \(\.-tag req\)\n {8})"(\w+)"/gm);
  assert.deepEqual([...new Set([...handled].map(m => m[1]))].sort(), [...new Set(fixtures.map(f => f.request.tag))].sort());
});

test("the fixtures hold every query the core answers", () => {
  assert.deepEqual(Object.keys(queries).sort(), fixtures.flatMap(f => f.request.query?.tag ?? []).sort());
});

test("copies and downloads were delivered", () => {
  assert.equal(delivered.length, 5);
  assert.deepEqual(delivered.slice(1), ["ACInput-openapi.yaml", "Master-OB-OpenAPI.yaml", "Master-OB-OpenAPI.core.yaml", "- One change"]);
});
