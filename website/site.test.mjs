import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import test from "node:test";

const WORKER_ROUTES = new Set(["/download", "/appcast.xml", "/catalog"]);
const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");

test("Wrangler serves the home page from public/", () => {
  assert.equal(JSON.parse(read("wrangler.jsonc")).assets.directory, "./public");
  assert.ok(existsSync(new URL("public/index.html", import.meta.url)));
});

test("home page references only published files and Worker routes", () => {
  const html = read("public/index.html");
  const css = read("public/styles.css");
  const paths = [
    ...[...html.matchAll(/(?:href|src)="(\/[^"#]*)"/g)].map((match) => match[1]),
    ...[...css.matchAll(/url\("(\/[^"]+)"\)/g)].map((match) => match[1]),
    ...[...read("public/site.mjs").matchAll(/from "(\/[^"]+)"/g)].map((match) => match[1]),
  ];
  assert.ok(paths.includes("/download"));
  for (const path of new Set(paths)) {
    if (path === "/" || WORKER_ROUTES.has(path)) continue;
    assert.ok(existsSync(new URL(`public${path}`, import.meta.url)), `missing public${path}`);
  }
  for (const anchor of html.matchAll(/href="#([^"]+)"/g)) {
    assert.match(html, new RegExp(`id="${anchor[1]}"`), `missing #${anchor[1]}`);
  }
});

test("home page avoids inline scripts and styles blocked by its CSP", () => {
  const html = read("public/index.html");
  assert.match(read("public/_headers"), /script-src 'self'; style-src 'self'/);
  assert.doesNotMatch(html, /<script(?![^>]*\bsrc=)[^>]*>/);
  assert.doesNotMatch(html, /\sstyle="|<style/);
});

test("the published report includes every measured model and separates unscored entries", async () => {
  const { renderReport } = await import("./build-report.mjs");
  const html = renderReport();
  const catalog = JSON.parse(read("../Sources/Fritz/ModelCatalog.json"));
  const rows = new Map([...html.matchAll(/<tr id="model-([^"]+)">(.+?)<\/tr>/g)]
    .map(([, id, row]) => [id, row]));
  assert.equal(rows.size, 183);
  assert.equal(html.match(/<progress /g).length, 5);
  for (const group of [catalog.local_chat, catalog.local_decision]) {
    for (const model of group.models) {
      if (model.local_evaluation?.suite !== "2026-12-14") continue;
      const row = rows.get(model.id);
      assert.ok(row, model.id);
      const cells = [...row.matchAll(/<td>([^<]*)<\/td>/g)].map(match => match[1]);
      const score = cells.at(group === catalog.local_chat ? -3 : -4);
      assert.equal(Number(score), model.local_evaluation.passed.length, model.id);
    }
  }
  assert.match(rows.get("ollama-medgemma-latest-d1d201b9e957"), /Missing required metadata/);
  for (const [, id] of html.matchAll(/href="#([^"]+)"/g)) assert.ok(html.includes(`id="${id}"`), id);
});
