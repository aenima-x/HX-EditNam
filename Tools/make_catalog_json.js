#!/usr/bin/env node
// make_catalog_json.js - the preset builder's model data as one JSON file for the Mac app.
// Reads hx-effects-nam-lite/tools/preset-builder/{fw-catalog,fair-costs,real-names}.js and writes Sources/HXCore/Resources/catalog.json.
// Run it again whenever one of those changes (HXCoreTests compares the result with the page and fails if it is stale):
//   node Tools/make_catalog_json.js
// Models are lists of [name, model], not objects: their order matters (which of two equal names gets a suffix, which
// model a preset id means) and Swift's JSON decoder doesn't keep an object's order.
"use strict";
const fs = require("fs"), path = require("path"), vm = require("vm");
const src = path.join(__dirname, "../hx-effects-nam-lite/tools/preset-builder");
global.window = global;
for (const f of ["fw-catalog.js", "fair-costs.js", "real-names.js"]) vm.runInThisContext(fs.readFileSync(path.join(src, f), "utf8"));

const model = m => ({ ...m, params: m.params.map(p => ({ ...p,
  meta: Object.fromEntries(Object.entries(p.meta || {}).filter(([, v]) => typeof v === "string")) })) });
const list = o => Object.entries(o).map(([name, m]) => ({ name, model: model(m) }));
const out = { version: 1, stock: list(FW_CATALOG.stock) };
for (const b of ["nam", "amps", "full"]) {
  const d = FW_CATALOG[b];
  out[b] = { changed: list(d.changed), removed: d.removed, ...(d.order ? { order: d.order } : {}) };
}
out.fairCosts = FAIR_COSTS; out.realNames = REAL_NAMES; out.cabMenuNames = CAB_MENU_NAMES;
const dest = path.join(__dirname, "../Sources/HXCore/Resources/catalog.json");
fs.writeFileSync(dest, JSON.stringify(out) + "\n");
console.log(`${dest}: ${fs.statSync(dest).size} bytes, ${out.stock.length} stock models`);
