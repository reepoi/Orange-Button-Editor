// The view keeps to fixed scales (design doc, Visual design): spacing and padding from
// SPACE, corner radii from RADII, and colours only by name from the palette in src/Main.elm,
// between its "Palette" and "End of the palette" comments. Prints each value off a scale and
// fails if there is one.
import fs from "node:fs";

const SPACE = [0, 2, 4, 6, 8, 12, 16, 24, 32, 48];
const RADII = [2, 4, 6, 12];
const file = new URL("../src/Main.elm", import.meta.url);
const lines = fs.readFileSync(file, "utf8").split("\n");
const start = lines.findIndex(l => l.startsWith("-- Palette"));
const end = lines.findIndex(l => l.startsWith("-- End of the palette"));
const bad = [];
const off = (n, scale) => !scale.includes(Number(n));

lines.forEach((l, i) => {
  const at = `src/Main.elm:${i + 1}`;
  for (const m of l.matchAll(/\bspacing(?:XY)? (\d+)(?: (\d+))?/g))
    for (const n of [m[1], m[2]].filter(Boolean)) if (off(n, SPACE)) bad.push(`${at} ${m[0]}`);
  for (const m of l.matchAll(/\bpadding(?:XY)? (\d+)(?: (\d+))?/g))
    for (const n of [m[1], m[2]].filter(Boolean)) if (off(n, SPACE)) bad.push(`${at} ${m[0]}`);
  for (const m of l.matchAll(/paddingEach \{([^}]*)\}/g))
    for (const v of m[1].matchAll(/= (\d+)/g)) if (off(v[1], SPACE)) bad.push(`${at} ${m[0]}`);
  for (const m of l.matchAll(/Border\.rounded (\d+)/g)) if (off(m[1], RADII)) bad.push(`${at} ${m[0]}`);
  if ((i < start || i > end) && /\brgba?(255)? [\d.]+ [\d.]+ [\d.]+/.test(l)) bad.push(`${at} a colour outside the palette: ${l.trim()}`);
});

if (start < 0 || end < start) bad.push("src/Main.elm has no Palette section");
if (bad.length) {
  console.log(bad.join("\n"));
  console.log(`${bad.length} values off the scales`);
  process.exit(1);
}
console.log("spacing, radii and colours keep to their scales");
