// The CloudFront Function that serves the app's routes (infra/modules/site/pages.js)
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";

const code = fs.readFileSync(new URL("../infra/modules/site/pages.js", import.meta.url), "utf8");
const served = (uri) => vm.runInNewContext(`${code}; handler({ request: { uri } }).uri`, { uri });

test("every route is index.html, with a dot in it or not", () => {
  for (const uri of ["/", "/index.html", "/gh/o/r/pull/12", "/gh/o/r/tree/v2.0", "/gh/o/r/tree/a/b.yaml"])
    assert.equal(served(uri), "/index.html");
});

test("the icon is itself", () => assert.equal(served("/ob.ico"), "/ob.ico"));
