# Recipes

## Draw a picture and register it as a piece

```js
const done = await kiln.draw(
  { prompt: "A brass lantern on a mossy stump, evening light", recipe: "z-image-turbo", seed: 7 },
  { piece: "lantern" },
);
return { file: done.file, piece: done.lineage?.piece, sha256: done.lineage?.sha256 };
```

## Detached batch: submit, then wait

```js
const a = await kiln.submit({ prompt: "a red toadstool on grey backdrop", recipe: "flux2-klein-4b", seed: 11 });
const b = await kiln.submit({ prompt: "a wooden crate on grey backdrop", recipe: "flux2-klein-4b", seed: 12 });
return await kiln.wait([...a.ids, ...b.ids]);
```

## Pixel-art prop workflow

```js
return await kiln.workflow("pixel-prop", {
  prompt: "a red toadstool",
  sizes: [32, 64, 128],
  colors: 32,
  seed: 7,
});
```

## Pure-Blood sprite passes after a draw

```js
const done = await kiln.draw({ prompt: "a mossy boulder, plain grey backdrop", recipe: "flux2-klein-4b", seed: 3 });
const cut = await sprite.cutout(done.file, "/tmp/boulder-cut.png", { bg: "auto", trim: true });
const grid = await sprite.grid(cut.out, "/tmp/boulder-grid.png", { size: "64x64", mode: "mode" });
const pal = await sprite.palette(grid.out, "/tmp/boulder.png", { colors: 24, dither: "bayer4" });
const pbr = await sprite.pbr("/tmp/boulder.png", "/tmp/boulder-pbr", { strength: 2.0 });
return { cut, grid, pal, pbr: pbr.files };
```

## Tileable material, normal map and contact sheet

```js
const tile = await kiln.workflow("material-texture", {
  prompt: "cork board",
  size: 512,
  seed: 11,
  normal_map: true,
  normal_strength: 4,
});
const sheet = await sprite.sheet("/tmp/cork-sheet.png", [tile.file, tile.normal.out], { cols: 2, tile: 256 });
return { seam: tile.seam, sheet };
```

## Studio: read taste, record only the person's exact words

```js
const report = await studio.taste({ minTrust: "fact" });
return { cases: report.cases, approves: report.approves, top: report.lines.slice(0, 5) };
```

```js
// Only when the person actually said these words about this picture:
return await studio.recordVerdict({
  asset: "/tmp/boulder.png",
  verdict: "keep",
  why: "that one, the moss reads right",
});
```
