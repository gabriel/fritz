import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import test from "node:test";

const WORKER_ROUTES = new Set(["/download", "/appcast.xml", "/catalog"]);
const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");

test("Wrangler serves the home page from public/", () => {
  assert.equal(JSON.parse(read("wrangler.jsonc")).assets.directory, "./public");
  assert.ok(existsSync(new URL("public/index.html", import.meta.url)));
});

for (const page of ["", "architecture/"]) {
  const html = read(`public/${page}index.html`);
  test(`/${page} references only published files, Worker routes and valid anchors`, () => {
    const paths = [...html.matchAll(/(?:href|src)="(\/[^"#]*)"/g)].map((match) => match[1]);
    for (const css of paths.filter((path) => path.endsWith(".css"))) {
      for (const match of read(`public${css}`).matchAll(/url\("(\/[^"]+)"\)/g)) paths.push(match[1]);
    }
    if (!page) {
      assert.ok(paths.includes("/download"));
      assert.ok(paths.includes("/architecture/"));
      for (const match of read("public/site.mjs").matchAll(/from "(\/[^"]+)"/g)) paths.push(match[1]);
    }
    for (const path of new Set(paths)) {
      if (path === "/" || WORKER_ROUTES.has(path)) continue;
      assert.ok(existsSync(new URL(`public${path}`, import.meta.url)), `missing public${path}`);
    }
    for (const [, anchor] of html.matchAll(/href="#([^"]+)"/g)) {
      assert.ok(html.includes(`id="${anchor}"`), `missing #${anchor}`);
    }
  });

  test(`/${page} avoids inline scripts and styles blocked by its CSP`, () => {
    assert.match(read("public/_headers"), /script-src 'self'; style-src 'self'/);
    assert.doesNotMatch(html, /<script(?![^>]*\bsrc=)[^>]*>/);
    assert.doesNotMatch(html, /\sstyle="|<style/);
  });
}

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
