import { accessSync, constants, existsSync, readFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const SERVER_NAME = "kiln";
export const SERVER_VERSION = (
  JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")) as { version: string }
).version;

export const DEFAULT_TIMEOUT_MS = 120_000;
export const MAX_TIMEOUT_MS = 30 * 60 * 1000;
export const MAX_OUTPUT_BYTES = 64 * 1024;
export const MAX_TOOL_CALLS = 128;

export const REPO = fileURLToPath(new URL("..", import.meta.url));
export const SKILLS_ROOT = path.join(REPO, "skills");

export interface Config {
  readonly kiln: string;
  readonly kilnDir: string;
  readonly sprite: string;
  readonly review: string;
  readonly home: string;
  readonly roots: readonly string[];
  readonly piecesDir: string;
  readonly creativeDir: string;
  readonly env: NodeJS.ProcessEnv;
}

const splitList = (raw: string | undefined): string[] =>
  (raw ?? "")
    .split(path.delimiter)
    .map((entry) => entry.trim())
    .filter(Boolean);

const executableOnPath = (name: string, env: NodeJS.ProcessEnv): string | undefined => {
  for (const dir of splitList(env.PATH)) {
    const candidate = path.join(dir, name);
    try {
      accessSync(candidate, constants.X_OK);
      return candidate;
    } catch {
      // Not here.
    }
  }
  return undefined;
};

const defaultSprite = (env: NodeJS.ProcessEnv): string => {
  const pinned = env.KILN_MCP_SPRITE ?? env.SPRITEKILN_BIN;
  if (pinned) return path.resolve(pinned);
  const sibling = path.resolve(REPO, "..", "spritekiln", "bin", "spritekiln");
  if (existsSync(sibling)) return sibling;
  return executableOnPath("spritekiln", env) ?? sibling;
};

const defaultKiln = (env: NodeJS.ProcessEnv): string => {
  const pinned = env.KILN_MCP_KILN ?? env.KILN_BIN;
  if (pinned) return path.resolve(pinned);
  const local = path.join(homedir(), ".local", "bin", "kiln");
  return existsSync(local) ? local : "kiln";
};

export const resolveConfig = (
  overrides: Partial<Config> = {},
  envSource: NodeJS.ProcessEnv = process.env,
): Config => {
  const env = overrides.env ?? envSource;
  const piecesDir = path.resolve(
    overrides.piecesDir ?? env.KILN_MCP_PIECES_DIR ?? path.join(homedir(), ".local", "share", "pieces"),
  );
  const creativeDir = path.resolve(
    overrides.creativeDir ?? env.KILN_MCP_CREATIVE_DIR ?? path.join(homedir(), ".local", "share", "creative"),
  );
  const kilnDir = path.resolve(
    overrides.kilnDir ?? env.KILN_MCP_KILN_DIR ?? env.KILN_DIR ?? path.join(homedir(), ".local", "share", "kiln"),
  );
  const home = path.resolve(overrides.home ?? env.KILN_MCP_HOME ?? path.join(homedir(), ".cache", "kiln-mcp"));
  const envRoots = splitList(env.KILN_MCP_ROOTS);
  const roots = (
    overrides.roots ??
    (envRoots.length > 0
      ? envRoots
      : [
          piecesDir,
          creativeDir,
          kilnDir,
          path.join(homedir(), ".cache"),
          path.join(homedir(), ".local", "share"),
          tmpdir(),
          "/tmp",
          REPO,
        ])
  ).map((root) => path.resolve(root));
  return {
    creativeDir,
    env,
    home,
    kiln: path.resolve(overrides.kiln ?? defaultKiln(env)),
    kilnDir,
    piecesDir,
    review: path.resolve(overrides.review ?? env.KILN_MCP_REVIEW ?? path.join(homedir(), ".local", "bin", "review")),
    roots,
    sprite: path.resolve(overrides.sprite ?? defaultSprite(env)),
  };
};
