// Runs each program off the main thread, so the server can end one that blocks.
import { parentPort } from "node:worker_threads";

import { Host, Runtime } from "psychoscript";
import type { Diagnostic } from "psychoscript";

import { API } from "./api.ts";
import type { ApiContext } from "./api.ts";
import { CAPABILITY_BY_PATH, NAMESPACES, functionNames, helpText } from "./catalog.ts";
import type { FunctionPath, Namespace, Parameter } from "./catalog.ts";
import { MAX_TOOL_CALLS } from "./config.ts";
import type { Config } from "./config.ts";
import { ToolError, suggestNames } from "./errors.ts";

export interface ToolCallRecord {
  readonly path: string;
  readonly ms: number;
  readonly ok: boolean;
}

export interface ExecuteError {
  readonly kind: string;
  readonly message: string;
  readonly location?: { readonly line: number; readonly column: number };
  readonly suggestions?: readonly string[];
}

export interface ExecuteEnvelope {
  readonly ok: boolean;
  readonly value?: unknown;
  readonly error?: ExecuteError;
  readonly logs: string[];
  readonly warnings: string[];
  readonly toolCalls: ToolCallRecord[];
  readonly toolCallsDropped: number;
  readonly truncated: boolean;
  readonly limits: { readonly timeoutMs: number; readonly maxOutputBytes: number };
  readonly ms: number;
}

export type WorkerInbound = {
  type: "run";
  runId: number;
  code: string;
  timeoutMs: number;
  maxOutputBytes: number;
  deadlineMs: number;
  config: Config;
  testSyncBlockMs?: number;
};

export type WorkerOutbound =
  | { type: "ready" }
  | { type: "result"; runId: number; envelope: ExecuteEnvelope };

const port = parentPort;
if (!port) throw new Error("worker-entry.ts must run inside a worker_thread.");

const send = (message: WorkerOutbound): void => port.postMessage(message);

const normalizeArgs = (path: FunctionPath, raw: readonly unknown[]): unknown[] => {
  const args = [...raw];
  if (path === "kiln.wait" && args.length >= 1 && typeof args[0] === "string") return [args];
  if (path === "kiln.stop" && args.length >= 1 && typeof args[0] === "string") {
    const strings = args.filter((one): one is string => typeof one === "string");
    const rest = args.filter((one) => typeof one !== "string");
    return [strings, ...rest];
  }
  if (path === "kiln.workflow" && args[0] !== null && typeof args[0] === "object" && !Array.isArray(args[0])) {
    const entry = args[0] as Record<string, unknown>;
    if (typeof entry.name === "string") return [entry.name, entry.params ?? args[1] ?? {}];
  }
  if (path === "studio.piece" && args.length >= 2 && typeof args[0] === "string" && typeof args[1] === "string") {
    return [{ path: args[1], piece: args[0] }];
  }
  if (path === "kiln.recipes" && args[0] !== null && typeof args[0] === "object") {
    const entry = args[0] as Record<string, unknown>;
    return [entry.name ?? undefined];
  }
  if (path === "kiln.doctor" && args[0] !== null && typeof args[0] === "object") {
    const entry = args[0] as Record<string, unknown>;
    return [entry.recipe ?? entry.name ?? undefined];
  }
  return args;
};

const shapeKeys = (parameter: Parameter): string[] => {
  const schema = parameter.schema as unknown as { shape?: Record<string, unknown> };
  return schema.shape === undefined ? [] : Object.keys(schema.shape);
};

const parseArgs = (path: FunctionPath, parameters: readonly Parameter[], raw: readonly unknown[]): unknown[] => {
  const args = normalizeArgs(path, raw);
  const parsed: unknown[] = [];
  for (let i = 0; i < parameters.length; i += 1) {
    const parameter = parameters[i]!;
    if (parameter.rest === true) {
      for (const rest of args.slice(i)) {
        const result = parameter.schema.safeParse(rest);
        if (!result.success) {
          const issue = result.error.issues[0]!;
          throw new ToolError("InvalidArguments", `${path}: ${parameter.name}: ${issue.message}`);
        }
        parsed.push(result.data);
      }
      return parsed;
    }
    if (i >= args.length) {
      if (parameter.optional === true) {
        parsed.push(undefined);
        continue;
      }
      throw new ToolError(
        "InvalidArguments",
        `${path} needs argument '${parameter.name}'.`,
        parameters.map((one) => `${one.name}${one.optional === true ? "?" : ""}`),
      );
    }
    const result = parameter.schema.safeParse(args[i]);
    if (!result.success) {
      const issue = result.error.issues[0]!;
      const keys = shapeKeys(parameter);
      const suggestions =
        issue.code === "unrecognized_keys" && keys.length > 0
          ? suggestNames(String((issue as { keys?: string[] }).keys?.[0] ?? ""), keys)
          : undefined;
      const at = issue.path.length > 0 ? `${issue.path.join(".")}: ` : "";
      throw new ToolError(
        "InvalidArguments",
        `${path}: ${parameter.name}: ${at}${issue.message}`,
        suggestions,
      );
    }
    parsed.push(result.data);
  }
  if (args.length > parameters.length) {
    throw new ToolError(
      "InvalidArguments",
      `${path} takes ${parameters.length} argument${parameters.length === 1 ? "" : "s"}, got ${args.length}.`,
    );
  }
  return parsed;
};

type Call = (path: FunctionPath, args: readonly unknown[]) => Promise<unknown>;

const makeNamespace = (namespace: Namespace, call: Call) => {
  const names = functionNames(namespace);
  return Host.namespace({
    keys: (at) => (at.length === 0 ? names : []),
    resolve: (at) => {
      const name = at.join(".");
      if (at.length !== 1 || !names.includes(name)) {
        return Host.missing(
          `Unknown function ${namespace}.${name}.`,
          suggestNames(name, names).map((entry) => `${namespace}.${entry}`),
        );
      }
      return Host.fn((args) => call(`${namespace}.${name}` as FunctionPath, args), { type: "async" });
    },
  });
};

const formatDiagnostic = (diagnostic: Diagnostic): ExecuteError => ({
  kind: diagnostic.kind,
  message: diagnostic.message,
  ...(diagnostic.location
    ? { location: { column: diagnostic.location.column, line: diagnostic.location.line } }
    : {}),
  ...(diagnostic.suggestions?.length ? { suggestions: [...diagnostic.suggestions] } : {}),
});

const executeRun = async (message: Extract<WorkerInbound, { type: "run" }>): Promise<void> => {
  const started = performance.now();
  const context: ApiContext = { config: message.config, deadlineMs: message.deadlineMs };
  const toolCalls: ToolCallRecord[] = [];
  let toolCallsDropped = 0;
  let calls = 0;

  const call: Call = async (path, rawArgs) => {
    const from = performance.now();
    let ok = false;
    try {
      calls += 1;
      if (calls > MAX_TOOL_CALLS) {
        throw new ToolError("CallLimitExceeded", `A program may make ${MAX_TOOL_CALLS} calls.`);
      }
      if (message.testSyncBlockMs) {
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, message.testSyncBlockMs);
      }
      const capability = CAPABILITY_BY_PATH.get(path);
      if (capability === undefined) throw new ToolError("NotFound", `${path} is not a function.`);
      const args = parseArgs(path, capability.parameters, rawArgs);
      const run = API[path];
      const value = await run(args, context);
      ok = true;
      return value;
    } catch (error) {
      const known = error instanceof ToolError ? error : undefined;
      throw Host.fail(
        known?.kind ?? "HostError",
        error instanceof Error ? error.message : String(error),
        known?.suggestions,
      );
    } finally {
      if (toolCalls.length < MAX_TOOL_CALLS) {
        toolCalls.push({ ms: Math.round(performance.now() - from), ok, path });
      } else {
        toolCallsDropped += 1;
      }
    }
  };

  const limits = { maxOutputBytes: message.maxOutputBytes, timeoutMs: message.timeoutMs };
  const base = () => ({ limits, ms: Math.round(performance.now() - started), toolCalls, toolCallsDropped });

  try {
    const runtime = Runtime.make({
      globals: () => ({
        help: Host.fn((args) => helpText(typeof args[0] === "string" ? args[0] : undefined), { type: "sync" }),
        ...Object.fromEntries(NAMESPACES.map((namespace) => [namespace, makeNamespace(namespace, call)])),
      }),
      limits,
      translate: { functions: "drop", promises: "await" },
      typescript: false,
    });
    const result = await runtime.execute(message.code);
    const envelope: ExecuteEnvelope = {
      ...base(),
      logs: result.logs ? [...result.logs] : [],
      truncated: Boolean(result.truncated),
      warnings: result.ok && result.warnings ? result.warnings.map((warning) => warning.message) : [],
      ...(result.ok ? { ok: true, value: result.value } : { error: formatDiagnostic(result.error), ok: false }),
    };
    send({ envelope, runId: message.runId, type: "result" });
  } catch (error) {
    send({
      envelope: {
        ...base(),
        error: { kind: "RuntimeError", message: error instanceof Error ? error.message : String(error) },
        logs: [],
        ok: false,
        truncated: false,
        warnings: [],
      },
      runId: message.runId,
      type: "result",
    });
  }
};

port.on("message", (message: WorkerInbound) => {
  if (message.type === "run") void executeRun(message);
});

await Runtime.warmup();
send({ type: "ready" });
