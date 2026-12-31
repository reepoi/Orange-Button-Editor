// What a workspace holds after each thing that happens to it: what its changes are measured from,
// and whether there is anything to save. GitHub is a fake, where every commit holds the bundled file.
import test, { after, before, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { start } from "./app.mjs";

let app;
let id = 0;
before(async () => { app = await start(); });
after(() => app?.stop());

const pullSource = { kind: "pull", owner: "bob", repo: "Taxonomy", number: 8 };
const send = (tag, fields = {}) => app.bridge.handle({ id: ++id, tag, db: "w", ...fields });
const describe = text => send("Apply", { edit: { tag: "SetDescription", id: "ACInput", text } });
const saveNew = () => send("Save", { onto: false, branch: "mine", message: "m" });
const saveOnto = () => send("Save", { onto: true, message: "m" });
const unsaved = () => Boolean(app.workspace.unsaved_QMARK_());

async function ok(answer, tag) {
  const a = await answer;
  assert.equal(a.tag, tag, a.error);
  return a;
}

async function open(source) {
  await ok(send("SignIn", { token: "t" }), "SignedIn");
  await ok(send("Open", { source }), "Opened");
}

beforeEach(async () => {
  app.meanwhile = null;
  await send("Close");
});

test("an edit is unsaved until it is undone or saved", async () => {
  await open({ kind: "bundled" });
  assert.equal(unsaved(), false);
  await ok(describe("Edited."), "Applied");
  assert.equal(unsaved(), true);
  await ok(send("Undo"), "Applied");
  assert.equal(unsaved(), false);
  await ok(describe("Edited."), "Applied");
  await ok(saveNew(), "Saved");
  assert.equal(unsaved(), false);
});

test("saved on a new branch, a pull request's changes are measured from the commit", async () => {
  await open(pullSource);
  await ok(describe("Edited."), "Applied");
  await ok(saveNew(), "Saved");
  const changes = await ok(send("Changes"), "Changes");
  assert.deepEqual([changes.edits.length, changes.unsaved], [0, 0]);
});

test("saved on its own branch, a pull request's changes are still measured from its base", async () => {
  await open(pullSource);
  await ok(describe("Edited."), "Applied");
  // asked for before the save too, so that what was imported then must be let go of
  assert.equal((await ok(send("Changes"), "Changes")).unsaved, 1);
  await ok(saveOnto(), "Saved");
  const changes = await ok(send("Changes"), "Changes");
  assert.deepEqual([changes.edits.length, changes.unsaved], [1, 0]);
});

test("a branch that becomes a pull request has its changes measured from where it left main", async () => {
  await open({ kind: "github", owner: "bob", repo: "Taxonomy", ref: "units" });
  await ok(describe("Edited."), "Applied");
  await ok(saveOnto(), "Saved");
  assert.equal((await ok(send("Changes"), "Changes")).edits.length, 0);
  await ok(send("OpenPull", { title: "t" }), "Pull");
  const changes = await ok(send("Changes"), "Changes");
  assert.deepEqual([changes.edits.length, changes.unsaved], [1, 0]);
});

test("a renamed workspace is known by its new name only, and a closed one by none", async () => {
  await open({ kind: "bundled" });
  await ok(describe("Edited."), "Applied");
  await ok(send("Rename", { to: "x" }), "Renamed");
  assert.match((await ok(send("Changes"), "Failed")).error, /No open workspace named w/);
  await ok(send("Changes", { db: "x" }), "Changes");
  await ok(send("Close", { db: "x" }), "Closed");
  assert.match((await ok(send("Changes", { db: "x" }), "Failed")).error, /No open workspace named x/);
  assert.equal(unsaved(), false);
});

test("a file closed while it loads does not open", async () => {
  const opening = send("Open", { source: { kind: "bundled" } });
  await ok(send("Close"), "Closed");
  await ok(opening, "Nothing");
  assert.equal(app.workspace.find_open("w"), undefined);
});
