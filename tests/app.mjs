// The bridge running in Node for its tests, with a fake GitHub, clipboard and downloads.
import assert from "node:assert/strict";
import fs from "node:fs";
import { createServer } from "vite";

export const root = new URL("..", import.meta.url).pathname;
export const taxonomy = fs.readFileSync(`${root}Master-OB-OpenAPI.yaml`, "utf8");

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

// Signing in with GitHub: the popup comes straight back with a code
function signIn() {
  const channels = new Set();
  globalThis.BroadcastChannel = class extends EventTarget {
    constructor() { super(); channels.add(this); }
    postMessage(data) { for (const c of channels) if (c !== this) queueMicrotask(() => c.dispatchEvent(new MessageEvent("message", { data }))); }
  };
  const popup = {
    set location(url) {
      new BroadcastChannel().postMessage({ type: "callback", code: "code", state: new URL(url).searchParams.get("state") });
    },
  };
  globalThis.window = { open: () => popup };
  globalThis.location = new URL("http://app/");
}

export async function start() {
  // main is the taxonomy on main when it is not the bundled one;
  // meanwhile(method, path, body) runs before GitHub answers, for what happens while a request waits;
  // it may give a {status, body} to answer instead
  const app = { delivered: [], main: null, meanwhile: null };
  globalThis.fetch = async (input, options) => {
    const url = new URL(input, "http://app");
    if (url.host === "api.github.com") {
      // GitHub lets a browser keep an answer for a minute, which would then be out of date
      assert.equal(options.cache, "no-cache");
      const late = new Promise((_, reject) => options.signal.addEventListener("abort", () => reject(options.signal.reason)));
      const refusal = await Promise.race([app.meanwhile?.(options.method, url.pathname, options.body), late]);
      if (refusal) return new Response(JSON.stringify(refusal.body), { status: refusal.status });
    }
    const body = url.pathname.startsWith("/auth/") ? { token: "t", expiresIn: 28800 }
      : url.host !== "api.github.com" ? taxonomy
      : url.pathname.endsWith("/pulls") ? (options.method === "POST" ? pull : [pull])
      : app.main && url.pathname.includes("/contents/") && url.searchParams.get("ref") === "main-sha" ? app.main
      : gitHub(url);
    assert.notEqual(body, null, `the fake has no ${url}`);
    return new Response(typeof body === "string" ? body : JSON.stringify(body), { status: 200 });
  };
  Object.defineProperty(globalThis, "navigator", { value: { clipboard: { writeText: async text => app.delivered.push(text) }, locks: { request: async (...args) => args.at(-1)() } }, configurable: true });
  signIn();
  globalThis.document = { createElement: () => ({ click() { app.delivered.push(this.download); } }) };
  URL.createObjectURL = () => "blob:x";
  URL.revokeObjectURL = () => {};
  // through Vite, as in the app: the bridge imports the bundled file's address
  const server = await createServer({ root, configFile: false, logLevel: "error", appType: "custom", server: { middlewareMode: true, ws: false, watch: null } });
  app.bridge = await server.ssrLoadModule("/out/bridge.mjs");
  app.workspace = await server.ssrLoadModule("/out/workspace.mjs");
  app.queries = (await server.ssrLoadModule("/core/out/taxonomy/queries.mjs")).queries;
  app.stop = () => server.close();
  return app;
}
