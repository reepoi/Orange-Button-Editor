// What each event does to the sign-in, and that the tabs agree in whatever order events reach them.
import test from "node:test";
import assert from "node:assert/strict";
import fc from "fast-check";
import { awaits_QMARK_ as awaits, initial, step, works_QMARK_ as works } from "../out/signin.mjs";

const session = (token, more = {}) => ({ token, login: "tester", name: "", expiresAt: 1e9, signIn: "first", ...more });
const signedIn = token => ({ is: "in", session: session(token) });
const joining = { is: "joining" };
const out = { is: "out" };
const does = result => result.effects.map(e => e.do);

test("a tab starts signed in, joining or signed out", () => {
  assert.deepEqual(initial(session("a"), "first"), signedIn("a"));
  assert.deepEqual(initial(session("a"), null), out);
  assert.deepEqual(initial(session("a"), "second"), out);
  assert.deepEqual(initial(session("a", { signIn: undefined }), "first"), out);
  assert.deepEqual(initial(null, "first"), out);
  assert.deepEqual(step(out, { type: "start", flagged: false }), { state: out, effects: [] });
  assert.deepEqual(step(out, { type: "start", flagged: true }), { state: joining, effects: [{ do: "renew" }] });
  assert.deepEqual(step(signedIn("a"), { type: "start", flagged: true }), { state: signedIn("a"), effects: [] });
});

test("a renewal is taken only in place of what it renews", () => {
  const renewed = stale => ({ type: "renewed", stale, session: session("b") });
  assert.deepEqual(step(signedIn("a"), renewed("a")).state, signedIn("b"));
  assert.deepEqual(step(joining, renewed(undefined)).state, signedIn("b"));
  for (const [state, stale] of [[out, "a"], [out, undefined], [signedIn("c"), "a"], [signedIn("c"), undefined], [joining, "a"]])
    assert.deepEqual(step(state, renewed(stale)), { state, effects: [] });
});

test("a renewal that was refused does not end a sign-in made since", () => {
  assert.deepEqual(step(signedIn("new"), { type: "ended", stale: undefined }), { state: signedIn("new"), effects: [] });
  assert.deepEqual(does(step(signedIn("a"), { type: "ended", stale: "a" })), ["end-others", "tell-elm"]);
});

test("a tab that is signed out takes another's new sign-in, and not its renewed token", () => {
  const heard = isNew => ({ type: "heard-token", session: session("b"), new: isNew });
  assert.deepEqual(step(out, heard(true)).state, signedIn("b"));
  assert.deepEqual(step(out, heard(false)), { state: out, effects: [] });
  assert.deepEqual(step(joining, heard(false)).state, signedIn("b"));
});

test("an older token than the one here is not taken", () => {
  const older = { type: "heard-token", session: session("a", { expiresAt: 5 }), new: false };
  assert.deepEqual(step(signedIn("b"), older), { state: signedIn("b"), effects: [] });
});

test("a session about to expire is not shared", () => {
  assert.deepEqual(does(step(signedIn("a"), { type: "heard-want", now: 0 })), ["share"]);
  assert.deepEqual(does(step(signedIn("a"), { type: "heard-want", now: 1e9 - 1000 })), []);
});

test("a token about to expire works until it does", () => {
  assert.equal(works(session("a"), 1e9 - 1), true);
  assert.equal(works(session("a"), 1e9), false);
  assert.equal(works(session("a", { expiresAt: null }), 1e9), true);
  assert.equal(works(null, 0), false);
});

test("Elm is told only when who is signed in changes, and not of what it asked for", () => {
  assert.deepEqual(does(step(signedIn("a"), { type: "renewed", stale: "a", session: session("b") })), ["share"]);
  assert.deepEqual(does(step(signedIn("a"), { type: "heard-out" })), ["tell-elm"]);
  assert.deepEqual(does(step(joining, { type: "heard-out" })), []);
  assert.deepEqual(does(step(signedIn("a"), { type: "sign-out" })), ["end-others", "tell-elm"]);
  assert.deepEqual(does(step(out, { type: "signed-in", session: session("a") })), ["share"]);
});

// Tabs with a queue of messages from each to each, as a BroadcastChannel keeps only one sender's
// messages in order. One renewal runs at a time, as under the lock.
function run(kinds, moves) {
  const tabs = kinds.map(k => (k === "in" ? signedIn("t0") : joining));
  const queues = tabs.map(() => tabs.map(() => []));
  let made = 0;
  let renewing = null;
  const happened = (i, event) => {
    const { state, effects } = step(tabs[i], event);
    tabs[i] = state;
    for (const e of effects) {
      const message = e.do === "share" ? { type: "heard-token", session: e.session, new: e.new }
        : e.do === "end-others" ? { type: "heard-out" } : null;
      if (message) tabs.forEach((_, j) => { if (j !== i) queues[i][j].push(message); });
    }
  };
  const finish = () => {
    if (!renewing) return;
    const { i, stale } = renewing;
    renewing = null;
    made++;
    happened(i, { type: "renewed", stale, session: session(`t${made}`, { expiresAt: 1e9 + made }) });
  };
  const deliver = (i, j) => { if (queues[i][j].length) happened(j, queues[i][j].shift()); };
  const act = {
    begin: i => { if (!renewing && tabs[i].is !== "out") renewing = { i, stale: tabs[i].session?.token }; },
    finish,
    deliver,
    ask: (i, j) => { if (i !== j) queues[i][j].push({ type: "heard-want", now: 0 }); },
    signOut: i => happened(i, { type: "sign-out" }),
  };
  for (const [move, i, j] of moves) act[move](i % tabs.length, j % tabs.length);
  finish();
  while (queues.flat(2).length) tabs.forEach((_, i) => tabs.forEach((_, j) => deliver(i, j)));
  return tabs;
}

const move = fc.tuple(fc.constantFrom("begin", "finish", "deliver", "deliver", "ask"), fc.nat(2), fc.nat(2));
const kinds = fc.array(fc.constantFrom("in", "joining"), { minLength: 1, maxLength: 3 });

test("after signing out every tab is signed out, whatever was under way", () => {
  fc.assert(fc.property(kinds, fc.array(move), fc.nat(2), fc.array(move), (k, before, i, after) => {
    const tabs = run(k, [...before, ["signOut", i, 0], ...after]);
    assert.deepEqual(tabs.map(t => t.is), tabs.map(() => "out"));
  }), { numRuns: 2000 });
});

test("renewals leave every signed-in tab with the newest token", () => {
  fc.assert(fc.property(kinds.map(k => ["in", ...k.slice(1)]), fc.array(move), (k, moves) => {
    const tabs = run(k, moves).filter(t => t.is === "in");
    assert.equal(new Set(tabs.map(t => t.session.token)).size, 1);
  }), { numRuns: 2000 });
});

test("awaits? is false for a tab that signed out while it was joining", () => {
  assert.equal(awaits(joining, undefined), true);
  assert.equal(awaits(out, undefined), false);
});
