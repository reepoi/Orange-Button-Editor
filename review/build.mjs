// Keeps the line anchors of the review decks (review/*/deck.md) on their code.
//
// SlopScoop resolves `path::name` anchors with a treesitter query, which this repository has
// for its Clojure (squint) files but not for Elm, SQL or JavaScript. Those slides use line
// anchors, written by this script from a comment naming the code:
//
//   <!-- at src/Main.elm searchBox -->                 an Elm definition, with its doc comment
//   <!-- at src/Main.elm update/SearchKey -->          one branch of a case in a definition
//   <!-- at src/Main.elm respond/PChanges#2 -->        the second such branch in it
//   <!-- at core/sql/checks.sql from "A" until "B" --> from the line holding A to the line
//                                                      before the next one holding B (or the
//                                                      end of the file), blank lines trimmed
//   <!-- at e2e/x.mjs from "A" to "B" -->              the same, ending on the line holding B
//
// The line after each comment becomes `@code path:first-last`. Run it after the code moves:
//
//   node review/build.mjs          update the decks
//   node review/build.mjs --check  only report anchors that are out of date (exit 1 if any)

import fs from "node:fs";
import path from "node:path";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const check = process.argv.includes("--check");
const files = new Map();
const linesOf = p => {
  if (!files.has(p)) files.set(p, fs.readFileSync(path.join(root, p), "utf8").split("\n"));
  return files.get(p);
};

const trimEnd = (lines, first, last) => {
  while (last > first && lines[last - 1].trim() === "") last--;
  return last;
};

// An Elm top-level definition: [first, last] (1-based), from its doc comment, if any, to the
// line before the next top-level item
function elmDefinition(lines, name) {
  const head = lines.findIndex(l => l.startsWith(name + " :") || l.startsWith("type " + name + " ") || l.startsWith("type alias " + name + " ") || l === "type " + name);
  if (head < 0) throw new Error(`no definition ${name}`);
  let first = head;
  if (head > 0 && lines[head - 1].endsWith("-}")) {
    first = head - 1;
    while (first > 0 && !lines[first].startsWith("{-|")) first--;
  }
  let end = head + 1;
  // the definition line itself (`name args =`) is also at column 0
  if (lines[end] && lines[end].startsWith(name)) end++;
  while (end < lines.length && !(lines[end] !== "" && !/^\s/.test(lines[end]))) end++;
  return [first + 1, trimEnd(lines, head, end)];
}

// One branch of a case expression inside a definition: from `Ctor ... ->` to the line before
// the next line indented as far or less
function elmBranch(lines, name, branch) {
  const [ctor, nth = "1"] = branch.split("#");
  let seen = 0;
  const [first, last] = elmDefinition(lines, name);
  for (let i = first - 1; i < last; i++) {
    const t = lines[i].trim();
    if ((t.startsWith(ctor + " ") || t === ctor + " ->") && t.endsWith("->") && ++seen === Number(nth)) {
      const indent = lines[i].length - lines[i].trimStart().length;
      let end = i + 1;
      while (end < last && (lines[end].trim() === "" || lines[end].length - lines[end].trimStart().length > indent)) end++;
      return [i + 1, trimEnd(lines, i, end)];
    }
  }
  throw new Error(`no branch ${branch} in ${name}`);
}

function textRange(lines, from, to, inclusive) {
  const start = lines.findIndex(l => l.includes(from));
  if (start < 0) throw new Error(`no line with ${JSON.stringify(from)}`);
  let end = lines.findIndex((l, i) => i > start && l.includes(to));
  if (end < 0) {
    if (inclusive) throw new Error(`no line with ${JSON.stringify(to)} after ${JSON.stringify(from)}`);
    end = lines.length;
  } else if (inclusive) end++;
  return [start + 1, inclusive ? end : trimEnd(lines, start, end)];
}

function resolve(spec) {
  const m = spec.match(/^(\S+)\s+(.*)$/);
  if (!m) throw new Error(`cannot read ${spec}`);
  const [, file, rest] = m;
  const lines = linesOf(file);
  const text = rest.match(/^from "((?:[^"\\]|\\.)*)" (until|to) "((?:[^"\\]|\\.)*)"$/);
  let range;
  if (text) range = textRange(lines, JSON.parse(`"${text[1]}"`), JSON.parse(`"${text[3]}"`), text[2] === "to");
  else if (rest.includes("/")) range = elmBranch(lines, ...rest.split("/"));
  else range = elmDefinition(lines, rest);
  return `@code ${file}:${range[0]}-${range[1]}`;
}

let stale = 0;
let failed = 0;
for (const dir of fs.readdirSync(path.join(root, "review")).sort()) {
  const deck = path.join(root, "review", dir, "deck.md");
  if (!fs.existsSync(deck)) continue;
  const lines = fs.readFileSync(deck, "utf8").split("\n");
  const out = [];
  for (let i = 0; i < lines.length; i++) {
    out.push(lines[i]);
    const m = lines[i].match(/^<!-- at (.*) -->$/);
    if (!m) continue;
    let code;
    try {
      code = resolve(m[1]);
    } catch (e) {
      console.error(`review/${dir}/deck.md:${i + 1}: ${e.message}`);
      failed++;
      continue;
    }
    // Only a line range for the same file is ours to replace; a named anchor after the comment stays.
    if (/^@code \S+:\d+(-\d+)?$/.test(lines[i + 1] ?? "") && lines[i + 1].startsWith(code.split(":")[0] + ":")) {
      if (lines[i + 1] !== code) stale++;
      i++;
    } else stale++;
    out.push(code);
  }
  if (!check) fs.writeFileSync(deck, out.join("\n"));
}
if (check && stale) console.error(`${stale} anchors are out of date: run node review/build.mjs`);
process.exit(failed || (check && stale) ? 1 : 0);
