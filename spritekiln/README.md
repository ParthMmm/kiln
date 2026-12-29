# spritekiln

Pure-Blood 0.0.26 pixel and PBR passes for pictures, with no GPU and no Python. It depends only on Blood's `image` package and prints one line of JSON metrics on stdout for every command.

Commands: `cutout`, `grid`, `palette`, `seamless`, `normal`, `atlas`, `pbr`, `sheet`, `thumb`.

## Build and check

Builds with Blood 0.0.26, at `~/.blood/toolchains/v0.0.26/blood` or set `BLOOD`:

```sh
sh scripts/blood.sh
```

The script runs `blood check`, `blood lint`, `blood test` and `blood build spritekiln.main`, writing `bin/spritekiln`.

## Use

```sh
bin/spritekiln --help
bin/spritekiln cutout input.png cutout.png --bg auto --trim
bin/spritekiln grid cutout.png grid.png --size 32x32 --mode mode
bin/spritekiln palette grid.png palette.png --colors 16 --dither bayer4
```

Each command writes the output picture and prints JSON with `cmd`, `out`, `width`, `height`, `ms`, `sha256` and command-specific fields. The `mcp/` server resolves this binary from `SPRITEKILN_BIN`, then `bin/spritekiln` relative to this folder, then `spritekiln` on `PATH`.
