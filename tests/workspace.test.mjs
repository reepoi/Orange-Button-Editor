// What a workspace holds after each thing that happens to it: what its changes are measured from,
// and whether there is anything to save. GitHub is a fake, where every commit holds the bundled file.
import test, { after, before, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { start, taxonomy } from "./app.mjs";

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
  await ok(send("SignIn"), "SignedIn");
  await ok(send("Open", { source }), "Opened");
}

beforeEach(async () => {
  app.meanwhile = null;
  app.main = null;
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

// An edit made while GitHub is still answering a save. It is not in the commit.
function editDuringSave() {
  let edited = false;
  app.meanwhile = async (method, path) => {
    if (edited || method !== "POST" || !path.endsWith("/git/commits")) return;
    edited = true;
    await ok(describe("Edited while saving."), "Applied");
  };
  return () => assert.ok(edited, "nothing was edited during the save");
}

test("an edit made while a save onto its branch runs is not saved", async () => {
  await open(pullSource);
  await ok(describe("Edited."), "Applied");
  const wasEdited = editDuringSave();
  await ok(saveOnto(), "Saved");
  wasEdited();
  assert.equal(unsaved(), true);
  assert.equal((await ok(send("Changes"), "Changes")).unsaved, 1);
});

test("an edit made while a save on a new branch runs is not saved", async () => {
  await open({ kind: "bundled" });
  await ok(send("Apply", { edit: { tag: "SetDescription", id: "Device", text: "Edited." } }), "Applied");
  const wasEdited = editDuringSave();
  await ok(saveNew(), "Saved");
  wasEdited();
  assert.equal(unsaved(), true);
  assert.equal((await ok(send("Changes"), "Changes")).unsaved, 1);
});

test("requests that need the saved file at once import it once", async () => {
  await open({ kind: "bundled" });
  const { saved } = app.workspace.find_open("w");
  const [a, b] = await Promise.all([app.workspace.conn_of(saved), app.workspace.conn_of(saved)]);
  assert.equal(a, b);
});

test("an edit made while a take-back runs is kept, or the take-back refused, whenever it comes", async () => {
  await open({ kind: "bundled" });
  const outcomes = new Set();
  for (const ticks of [0, 1, 2, 4, 8, 16]) {
    await ok(describe(`Edited ${ticks}.`), "Applied");
    const { edits } = await ok(send("Changes"), "Changes");
    const reverting = send("Revert", { indexes: [0], listed: edits });
    for (let i = 0; i < ticks; i++) await null;
    await ok(send("Apply", { edit: { tag: "SetDescription", id: "Device", text: `Kept ${ticks}.` } }), "Applied");
    outcomes.add((await reverting).tag);
    const { rows } = await ok(send("Query", { query: { tag: "Header", schema: "Device" } }), "Rows");
    assert.equal(rows[0].description, `Kept ${ticks}.`, `after ${ticks} ticks`);
    while ((await send("Undo")).tag === "Applied");
  }
  assert.deepEqual([...outcomes].sort(), ["Applied", "Failed"]);
});

// Lists as long as the ones the person looked at, with other edits in them
const describeIn = (db, id, text) => send("Apply", { db, edit: { tag: "SetDescription", id, text } });
const description = async (db, id) =>
  (await ok(send("Query", { db, query: { tag: "Header", schema: id } }), "Rows")).rows[0].description;

test("a take-back is refused when another change has taken the place of the one listed", async () => {
  await open({ kind: "bundled" });
  await ok(describe("Listed."), "Applied");
  const { edits } = await ok(send("Changes"), "Changes");
  await ok(send("Undo"), "Applied");
  await ok(describeIn("w", "Device", "Not listed."), "Applied");
  assert.match((await ok(send("Revert", { indexes: [0], listed: edits }), "Failed")).error, /changes have changed/);
  assert.equal(await description("w", "Device"), "Not listed.");
  const now = (await ok(send("Changes"), "Changes")).edits;
  await ok(send("Revert", { indexes: [0], listed: now }), "Applied");
  assert.notEqual(await description("w", "Device"), "Not listed.");
});

test("bringing in is refused when the other side holds another change than the one listed", async () => {
  await open({ kind: "bundled" });
  await ok(send("Open", { db: "other", source: { kind: "bundled" } }), "Opened");
  await ok(describeIn("other", "ACInput", "Listed."), "Applied");
  const other = { otherDb: "other", source: { kind: "bundled" } };
  const { edits } = await ok(send("Compare", other), "Compared");
  await ok(send("Undo", { db: "other" }), "Applied");
  await ok(describeIn("other", "Device", "Not listed."), "Applied");
  assert.match((await ok(send("BringIn", { ...other, dropped: [], listed: edits }), "Failed")).error, /One side has changed/);
  assert.notEqual(await description("w", "Device"), "Not listed.");
  const now = (await ok(send("Compare", other), "Compared")).edits;
  await ok(send("BringIn", { ...other, dropped: [], listed: now }), "Applied");
  assert.equal(await description("w", "Device"), "Not listed.");
  await ok(send("Close", { db: "other" }), "Closed");
});

// main holds what others merged since the bundled file was made
const mergedSince = change => { app.main = change(taxonomy); };
const acInput = /(\n    ACInput:\n(?:      .*\n)*?      description: ).*\n/;

test("an edit made while a save runs is not lost to what main brought", async () => {
  mergedSince(text => {
    assert.match(text, acInput);
    return text.replace(acInput, "$1Merged by others.\n");
  });
  await open({ kind: "bundled" });
  await ok(describeIn("w", "Device", "Edited."), "Applied");
  const wasEdited = editDuringSave(); // of ACInput too
  const saved = await saveNew();
  wasEdited();
  assert.equal(await description("w", "ACInput"), "Edited while saving.");
  assert.equal(saved.tag, "Failed");
  assert.match(saved.error, /The save itself was made/);
});

test("a pull request's description holds only what is in it", async () => {
  await open({ kind: "github", owner: "bob", repo: "Taxonomy", ref: "units" });
  await ok(describe("In the pull request."), "Applied");
  await ok(saveOnto(), "Saved");
  let body = null;
  app.meanwhile = async (method, path, sent) => {
    if (path.includes("/compare/")) await ok(describeIn("w", "Device", "Made meanwhile."), "Applied");
    if (method === "POST" && path.endsWith("/pulls")) ({ body } = JSON.parse(sent));
  };
  await ok(send("OpenPull", { title: "t" }), "Pull");
  assert.match(body, /ACInput/);
  assert.doesNotMatch(body, /Device/);
  app.meanwhile = null;
  assert.equal((await ok(send("Changes"), "Changes")).unsaved, 1);
});

test("an edit that is refused, or an undo of nothing, leaves what is unsaved as it was counted", async () => {
  await open({ kind: "bundled" });
  const refused = () => ok(send("Apply", { edit: { tag: "RenameSchema", id: "ACInput", name: "Device" } }), "Failed");
  await ok(describe("Edited."), "Applied");
  await ok(saveNew(), "Saved");
  await refused();
  assert.equal(unsaved(), false);
  await ok(send("Undo"), "Applied");
  assert.equal((await ok(send("Changes"), "Changes")).unsaved, 1);
  await refused();
  await ok(send("Undo"), "Nothing");
  assert.equal(unsaved(), true);
});

test("a branch GitHub refuses is said to be there already, or to have moved on, only when it is", async () => {
  const refuse = (method, message) => {
    app.meanwhile = async (m, path) => (m === method && path.includes("/git/refs") ? { status: 422, body: { message } } : null);
  };
  await open({ kind: "github", owner: "bob", repo: "Taxonomy", ref: "units" });
  await ok(describe("Edited."), "Applied");
  refuse("POST", "Reference already exists");
  assert.match((await ok(saveNew(), "Failed")).error, /A branch named mine already exists/);
  refuse("POST", "refs/heads/a..b is not a valid ref name.");
  assert.match((await ok(saveNew(), "Failed")).error, /^GitHub refused it: .*not a valid ref name/);
  refuse("PATCH", "Update is not a fast forward");
  assert.match((await ok(saveOnto(), "Failed")).error, /has commits this workspace does not have/);
  refuse("PATCH", "Reference does not exist");
  assert.match((await ok(saveOnto(), "Failed")).error, /^GitHub refused it: Reference does not exist/);
});
