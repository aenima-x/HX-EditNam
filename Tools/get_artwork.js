// Puts HX Edit's pictures of the models, and its icon, in Artwork for make_app.sh to put in the app.
//   node Tools/get_artwork.js FOLDER
// FOLDER: catalog/HX_ModelCatalog.json, icons/models/*.png, icons/ui/main/0015_212x43.png and 0061_762x90.png (the logos) and app-icon/AppIcon.icns, taken out of HX Edit.
// They are Line 6's, not this repository's: Artwork is in .gitignore, and the app does without them.
const fs = require("fs"), path = require("path");
const from = process.argv[2], to = path.join(__dirname, "../Artwork");
if (!from) { console.error("usage: node Tools/get_artwork.js FOLDER"); process.exit(1); }

const image = {};                    // by HX Edit's model id: the firmware's name, without Mono or Stereo
(function walk(o) {
  if (!o || typeof o !== "object") return;
  if (typeof o.id === "string" && o.image) image[o.id] = o.image;
  Object.values(o).forEach(walk);
})(JSON.parse(fs.readFileSync(path.join(from, "catalog/HX_ModelCatalog.json"))).categories);

const catalog = JSON.parse(fs.readFileSync(path.join(__dirname, "../Sources/HXCore/Resources/catalog.json")));
const stock = new Map(catalog.stock.map(e => [e.name, e.model.display]));
const models = {}, without = [];
for (const { name, model } of [...catalog.stock, ...["nam", "amps", "full"].flatMap(b => catalog[b].changed)]) {
  const base = name.replace(/(Mono|Stereo)(V\d+|_Victoria)?$/, (_, a, v) => /^V/.test(v || "") ? v : "");
  const file = image[name] || image[base] || (base === "EuclideanDelay" ? "FX_HX_DELAY_EuclideanDelay.png" : null);
  // hx-effects-nam-lite's own effects take over a stock model's name, not its looks
  const own = stock.has(name) && stock.get(name) !== model.display;
  if (own || !file || !fs.existsSync(path.join(from, "icons/models", file))) without.push(model.display);
  else models[name + "|" + model.display] = file;
}
fs.mkdirSync(path.join(to, "models"), { recursive: true });
const files = new Set(Object.values(models));
for (const f of files) fs.copyFileSync(path.join(from, "icons/models", f), path.join(to, "models", f));
fs.copyFileSync(path.join(from, "app-icon/AppIcon.icns"), path.join(to, "AppIcon.icns"));
for (const [file, name] of [["0015_212x43.png", "logo.png"], ["0061_762x90.png", "hx-effects.png"]]) {
  const logo = path.join(from, "icons/ui/main", file);
  if (fs.existsSync(logo)) fs.copyFileSync(logo, path.join(to, name));
}
fs.writeFileSync(path.join(to, "models.json"), JSON.stringify(models, null, 1));
console.log(`${Object.keys(models).length} models, ${files.size} pictures. Without one: ${without.join(", ")}`);
