import { mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { renderDeclarationsMarkdown } from "../src/catalog.ts";
import { listWorkflows } from "../src/workflows.ts";

const file = fileURLToPath(
  new URL("../skills/kiln-codemode/references/declarations.md", import.meta.url),
);
const wanted = renderDeclarationsMarkdown();

const registryFile = fileURLToPath(new URL("../workflows/recipes.json", import.meta.url));
const dglFiles = [
  "workflows/z-image-turbo.dgl",
  "workflows/pixel-art.dgl",
  "workflows/material-texture.dgl",
  "workflows/dgl/img2img.dgl",
  "workflows/dgl/inpaint.dgl",
  "workflows/dgl/edit.dgl",
  "workflows/dgl/multi-take.dgl",
  "workflows/dgl/material-pass.dgl",
];
const registry = `${JSON.stringify({ dgl: dglFiles, workflows: listWorkflows() }, null, 2)}\n`;

if (process.argv.includes("--check")) {
  if ((await readFile(file, "utf8").catch(() => "")) !== wanted) {
    console.error("declarations.md is out of date: run `npm run gen:docs`.");
    process.exitCode = 1;
  }
  if ((await readFile(registryFile, "utf8").catch(() => "")) !== registry) {
    console.error("workflows/recipes.json is out of date: run `npm run gen:docs`.");
    process.exitCode = 1;
  }
} else {
  await mkdir(path.dirname(file), { recursive: true });
  await writeFile(file, wanted);
  await mkdir(path.dirname(registryFile), { recursive: true });
  await writeFile(registryFile, registry);
}
