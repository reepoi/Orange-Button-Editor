// Comparing a workspace with another taxonomy and bringing edits in: from the taxonomy
// repository's main, from a branch named in the box, and from another open workspace. GitHub
// is a fake answering in the page (page.route). The steps run in order on one page.
import { test, expect } from "@playwright/test";
import fs from "node:fs";
import yaml from "../core/node_modules/js-yaml/dist/js-yaml.mjs";

test.describe.configure({ mode: "serial" });

const repo = "reepoi/Orange-Button-Taxonomy";
const bundled = fs.readFileSync(new URL("../Master-OB-OpenAPI.yaml", import.meta.url), "utf8");

// main has a new element, MainPower, which Device has as a member, and a new description of
// Device; the feature branch a new description of Comments
const mainDoc = yaml.load(bundled);
mainDoc.components.schemas.MainPower = { ...mainDoc.components.schemas.Power, description: "Power, as main has it." };
mainDoc.components.schemas.Device.properties.MainPower = { $ref: "#/components/schemas/MainPower" };
mainDoc.components.schemas.Device.description = "A device, as main describes it.";
const featureDoc = yaml.load(bundled);
featureDoc.components.schemas.Comments.description = "Comments, as the feature branch has them.";
const heads = { main: "1111111111111111111111111111111111111111", feature: "2222222222222222222222222222222222222222" };
const files = { [heads.main]: yaml.dump(mainDoc), [heads.feature]: yaml.dump(featureDoc) };

let page;
const errors = [];
const shot = n => page.screenshot({ path: test.info().outputPath(n + ".png") });

function answer(route, status, body) {
  return route.fulfill({
    status,
    headers: { "Access-Control-Allow-Origin": "*", "Content-Type": typeof body === "string" ? "text/plain" : "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

async function gitHub(route) {
  const req = route.request();
  const url = new URL(req.url());
  const path = decodeURIComponent(url.pathname);
  if (req.method() === "OPTIONS") {
    return route.fulfill({ status: 204, headers: { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "*" } });
  }
  const R = `/repos/${repo}`;
  const branch = path.match(/^\/repos\/[^/]+\/[^/]+\/branches\/(.+)$/);
  if (branch && path.startsWith(R) && heads[branch[1]]) return answer(route, 200, { name: branch[1], commit: { sha: heads[branch[1]] } });
  if (path === `${R}/contents/Master-OB-OpenAPI.yaml` && files[url.searchParams.get("ref")]) {
    return answer(route, 200, files[url.searchParams.get("ref")]);
  }
  if (path === R) return answer(route, 200, { full_name: repo, default_branch: "main", permissions: { push: false } });
  if (path === `${R}/pulls`) return answer(route, 200, []);
  return answer(route, 404, { message: "Not Found" });
}

const compareWith = () => page.locator("#compare-with");
const edit = re => page.getByRole("checkbox", { name: re });

test.beforeAll(async ({ browser, baseURL }) => {
  page = await browser.newPage({ baseURL, viewport: { width: 1400, height: 900 } });
  page.setDefaultTimeout(8000);
  page.on("pageerror", e => errors.push(e.message));
  await page.route("https://api.github.com/**", gitHub);
  await page.goto("/bundled?s=Device");
  await page.getByRole("heading", { name: "Members 22", exact: true }).waitFor();
});

test.afterAll(async () => {
  await page?.close();
});

test("a workspace with no changes can still be compared", async () => {
  await page.getByText("Compare…").click();
  await page.waitForURL(/view=changes/);
  await compareWith().getByText("Where it was opened: its own changes").waitFor();
  await page.getByText("No changes.").waitFor();
  await expect(page.locator("#diff-direction")).toHaveText("From where it was opened → to Master-OB-OpenAPI.yaml");
});

test("compared with main, it lists what main has", async () => {
  await compareWith().getByText(`main of ${repo}`).click();
  await page.waitForURL(u => u.searchParams.get("compare") === `/gh/${repo}/tree/main`);
  await expect(page.locator("#diff-direction")).toHaveText("From Master-OB-OpenAPI.yaml → to main on GitHub");
  await page.getByText(/^The edits that would make Master-OB-OpenAPI.yaml match main on GitHub/).waitFor();
  await edit(/^Create the element MainPower/).waitFor();
  await edit(/^Describe Device/).waitFor();
  await page.getByText("• Adds MainPower element").waitFor();
});

test("unticking a create unticks the edits that need it, and ticking one ticks what it needs", async () => {
  const all = await page.getByRole("checkbox").count();
  await edit(/^Create the element MainPower/).click();
  await expect(edit(/^Add MainPower to Device/)).toHaveAttribute("aria-checked", "false");
  await expect(edit(/^Describe Device/)).toHaveAttribute("aria-checked", "true");
  const left = await page.locator('[role=checkbox][aria-checked="true"]').count();
  expect(left).toBeLessThan(all - 1);
  await page.getByRole("button", { name: `Bring in ${left === 1 ? "1 edit" : left + " edits"}` }).waitFor();
  // ticking the member again ticks the create it needs
  await edit(/^Add MainPower to Device/).click();
  await expect(edit(/^Create the element MainPower/)).toHaveAttribute("aria-checked", "true");
  // leave MainPower out again
  await edit(/^Create the element MainPower/).click();
  await shot("compare-main");
});

test("bringing in applies the ticked edits as one, which undo takes back", async () => {
  await page.getByRole("button", { name: /^Bring in / }).click();
  await page.getByText("Changes (1)").waitFor();
  // only MainPower's edits are left to bring in
  await expect(edit(/^Describe Device/)).toHaveCount(0);
  await edit(/^Create the element MainPower/).waitFor();
  await page.getByText(/^Undo \(/).click();
  await page.getByText("Compare…").waitFor();
  await edit(/^Describe Device/).waitFor();
});

test("a reload restores the comparison", async () => {
  await page.reload();
  await edit(/^Describe Device/).waitFor();
  await expect(compareWith().getByRole("radio", { name: `main of ${repo}` })).toHaveAttribute("aria-checked", "true");
});

test("a branch named in the fields, as on the start screen", async () => {
  await compareWith().getByText("Another branch, tag, commit or pull request…").click();
  await expect(page.locator("#compare-owner")).toHaveValue("reepoi");
  await expect(page.locator("#compare-repo")).toHaveValue("Orange-Button-Taxonomy");
  await page.locator("#compare-ref").fill("feature");
  await page.locator("#compare-ref").press("Escape");
  await page.locator("#compare-ref").press("Enter");
  await page.waitForURL(u => u.searchParams.get("compare") === `/gh/${repo}/tree/feature`);
  await edit(/^Describe Comments/).waitFor();
  await expect(page.getByRole("checkbox")).toHaveCount(1);
  // what it is compared with becomes a choice of its own
  await expect(compareWith().getByRole("radio", { name: `feature of ${repo}` })).toHaveAttribute("aria-checked", "true");
});

test("the change log of a comparison copies as Markdown", async () => {
  await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.getByRole("button", { name: "Copy as Markdown" }).click();
  await expect.poll(() => page.evaluate(() => navigator.clipboard.readText())).toBe("- Updates the description of Comments");
});

test("empty fields are said", async () => {
  await compareWith().getByText("Another branch, tag, commit or pull request…").click();
  await expect(page.locator("#compare-ref")).toHaveValue("feature");
  await page.locator("#compare-ref").fill("");
  await page.getByRole("button", { name: "Compare", exact: true }).click();
  await page.getByText("Fill in the owner, the repository and the ref to compare with.").waitFor();
  await page.locator("#compare-ref").focus();
  await shot("compare-fields");
  await page.locator("#compare-ref").press("Escape");
});

test("another open workspace, as it is now", async () => {
  // open the feature branch in a tab of its own, from the start screen, and change it there
  await page.locator("#workspace-tabs").getByText("+", { exact: true }).click();
  await page.locator("#source-ref").fill("feature");
  await page.getByRole("button", { name: "Open", exact: true }).click();
  await page.waitForURL(u => u.pathname === `/gh/${repo}/tree/feature`);
  await page.locator("#search").fill("Comments");
  await page.locator("#schema-list").getByText("Comments", { exact: true }).click();
  await page.getByRole("button", { name: "Edit" }).click();
  await page.getByLabel("Description").fill("Comments, changed in the open workspace.");
  await page.getByRole("button", { name: "Done" }).click();
  await page.getByText("Changes (1)").waitFor();
  // back to the bundled file, compared with the open workspace
  await page.locator("#workspace-tabs").getByText("Master-OB-OpenAPI.yaml", { exact: true }).click();
  await page.waitForURL(u => u.pathname === "/bundled");
  if (!page.url().includes("view=changes")) await page.getByText("Compare…").click();
  await compareWith().getByText("feature (open)").click();
  await edit(/^Describe Comments: “Comments, changed in the open workspace.”/).waitFor();
  await page.getByRole("button", { name: "Bring in 1 edit" }).click();
  await page.getByText("Nothing to bring in: Master-OB-OpenAPI.yaml matches feature.").waitFor();
  await shot("compare-open");
  await page.getByText("Changes (1)").waitFor();
});

test("no page errors", () => {
  expect(errors).toEqual([]);
});
