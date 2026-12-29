import { existsSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";

import type { Config } from "./config.ts";
import { ToolError } from "./errors.ts";

const realOf = (candidate: string): string => {
  try {
    return realpathSync(candidate);
  } catch {
    return candidate;
  }
};

const inside = (candidate: string, root: string): boolean =>
  candidate === root || candidate.startsWith(root.endsWith(path.sep) ? root : `${root}${path.sep}`);

const expandHome = (raw: string): string =>
  raw === "~" ? homedir() : raw.startsWith("~/") ? path.join(homedir(), raw.slice(2)) : raw;

export const confinePath = (
  config: Config,
  raw: string,
  field: string,
  options: { readonly mustExist?: boolean; readonly kind?: "file" | "dir" } = {},
): string => {
  if (typeof raw !== "string" || raw.trim() === "") {
    throw new ToolError("InvalidArguments", `${field} must be a non-empty path.`);
  }
  if (raw.includes("\0")) {
    throw new ToolError("PathRefused", `${field} contains a NUL byte.`);
  }
  const resolved = path.resolve(expandHome(raw));
  const roots = config.roots.map((root) => path.resolve(root));
  if (!roots.some((root) => inside(resolved, root))) {
    throw new ToolError(
      "PathRefused",
      `${field} must be inside a named root (${roots.join(", ")}); got ${resolved}.`,
    );
  }
  let real = resolved;
  try {
    real = realpathSync(resolved);
  } catch {
    try {
      real = path.join(realpathSync(path.dirname(resolved)), path.basename(resolved));
    } catch {
      real = resolved;
    }
  }
  const realRoots = roots.map(realOf);
  if (!realRoots.some((root) => inside(real, root))) {
    throw new ToolError("PathRefused", `${field} resolves outside the named roots through a link.`);
  }
  if (options.mustExist && !existsSync(real)) {
    throw new ToolError("NotFound", `${field} does not exist: ${resolved}.`);
  }
  if (options.kind === "file" && existsSync(real)) {
    // Let callers that only pass a file path fail later with a clear message if it is a directory.
    try {
      const stat = realpathSync(real);
      if (stat.endsWith(path.sep)) {
        throw new ToolError("BadInput", `${field} is a directory, not a file.`);
      }
    } catch (error) {
      if (error instanceof ToolError) throw error;
    }
  }
  return resolved;
};

export const confineOptional = (
  config: Config,
  raw: string | undefined,
  field: string,
  options: { readonly mustExist?: boolean } = {},
): string | undefined =>
  raw === undefined || raw === "" ? undefined : confinePath(config, raw, field, options);
