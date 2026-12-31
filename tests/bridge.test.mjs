// The bridge answers every request the app can make. The requests are the shared fixtures, in
// order, each building on the last; the Elm tests check that the app's encoder produces exactly
// these. A request's fields are watched: the bridge must read each one, and none that is not there,
// so a name spelled two ways fails on one side or the other. GitHub is a fake.
import test, { after, before } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { root, start, taxonomy } from "./app.mjs";

const fixtures = JSON.parse(fs.readFileSync(`${root}tests/fixtures/requests.json`, "utf8"));

let app;
before(async () => { app = await start(); });
after(() => app?.stop());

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
    const answered = await app.bridge.handle(w.request);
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
  assert.deepEqual(Object.keys(app.queries).sort(), fixtures.flatMap(f => f.request.query?.tag ?? []).sort());
});

test("copies and downloads were delivered", () => {
  assert.equal(app.delivered.length, 5);
  assert.deepEqual(app.delivered.slice(1), ["ACInput-openapi.yaml", "Master-OB-OpenAPI.yaml", "Master-OB-OpenAPI.core.yaml", "- One change"]);
});
