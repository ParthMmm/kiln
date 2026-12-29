import { Worker } from "node:worker_threads";

import { MAX_OUTPUT_BYTES, DEFAULT_TIMEOUT_MS, MAX_TIMEOUT_MS } from "./config.ts";
import type { Config } from "./config.ts";
import type { ExecuteEnvelope, ExecuteError, WorkerInbound, WorkerOutbound } from "./worker-entry.ts";

const WORKER_URL = new URL("./worker-entry.ts", import.meta.url);

const truncateUtf8 = (text: string, maxBytes: number): string => {
  const bytes = Buffer.from(text, "utf8");
  if (bytes.byteLength <= maxBytes) return text;
  let end = Math.max(0, maxBytes);
  while (end > 0 && (bytes[end]! & 0xc0) === 0x80) end -= 1;
  return bytes.subarray(0, end).toString("utf8");
};

const clampEnvelope = (envelope: ExecuteEnvelope, max: number): ExecuteEnvelope => {
  const warnings = [...envelope.warnings];
  let { error, logs, truncated, value } = envelope;

  if (error && Buffer.byteLength(error.message, "utf8") > max) {
    error = { ...error, message: `${truncateUtf8(error.message, max - 32)}... [truncated]` };
    truncated = true;
    warnings.push(`Error message truncated to ${max} bytes.`);
  }

  const serialized = value === undefined ? undefined : JSON.stringify(value);
  if (serialized !== undefined && Buffer.byteLength(serialized, "utf8") > max) {
    const originalBytes = Buffer.byteLength(serialized, "utf8");
    value = { __truncatedPreview: truncateUtf8(serialized, max - 128), originalBytes };
    truncated = true;
    warnings.push(`Output truncated from ${originalBytes} bytes to ${max} bytes. Return less.`);
  }

  if (Buffer.byteLength(logs.join("\n"), "utf8") > max) {
    logs = [truncateUtf8(logs.join("\n"), max)];
    truncated = true;
    warnings.push(`Logs truncated to ${max} bytes.`);
  }

  return {
    ...envelope,
    ...(error ? { error } : {}),
    logs,
    truncated,
    ...(envelope.ok ? { value } : {}),
    warnings,
  };
};

export interface ExecuteOptions {
  readonly timeoutMs?: number;
  readonly signal?: AbortSignal;
  readonly testSyncBlockMs?: number;
}

export interface RunnerOptions {
  readonly config: Config;
}

export class ProgramRunner {
  private readonly config: Config;
  private worker: Worker | null = null;
  private ready: Promise<Worker> | null = null;
  private runSeq = 0;
  private queue: Promise<unknown> = Promise.resolve();
  private disposed = false;

  constructor(options: RunnerOptions) {
    this.config = options.config;
  }

  execute(code: string, options: ExecuteOptions = {}): Promise<ExecuteEnvelope> {
    const task = this.queue.then(() => this.runOnce(code, options));
    this.queue = task.catch(() => {});
    return task;
  }

  async dispose(): Promise<void> {
    this.disposed = true;
    if (this.worker) await this.kill(this.worker);
  }

  private forget(worker: Worker): void {
    if (this.worker === worker) {
      this.worker = null;
      this.ready = null;
    }
  }

  private async kill(worker: Worker): Promise<void> {
    this.forget(worker);
    await worker.terminate();
  }

  private ensureWorker(): Promise<Worker> {
    if (this.ready) return this.ready;
    const worker = new Worker(WORKER_URL, {
      resourceLimits: { maxOldGenerationSizeMb: 512, maxYoungGenerationSizeMb: 64 },
      workerData: this.config,
    });
    this.worker = worker;
    this.ready = new Promise<Worker>((resolve, reject) => {
      worker.on("message", (message: WorkerOutbound) => {
        if (message.type === "ready") resolve(worker);
      });
      worker.on("error", (error) => {
        this.forget(worker);
        reject(error);
      });
      worker.on("exit", (code) => {
        this.forget(worker);
        reject(new Error(`Worker exited before it was ready (code ${code}).`));
      });
    });
    return this.ready;
  }

  private async runOnce(code: string, options: ExecuteOptions): Promise<ExecuteEnvelope> {
    const timeoutMs = Math.min(Math.max(50, Math.floor(options.timeoutMs ?? DEFAULT_TIMEOUT_MS)), MAX_TIMEOUT_MS);
    const maxOutputBytes = MAX_OUTPUT_BYTES;
    const started = performance.now();
    const failed = (kind: string, message: string): ExecuteEnvelope => ({
      error: { kind, message },
      limits: { maxOutputBytes, timeoutMs },
      logs: [],
      ms: Math.round(performance.now() - started),
      ok: false,
      toolCalls: [],
      toolCallsDropped: 0,
      truncated: false,
      warnings: [],
    });

    if (this.disposed) return failed("Disposed", "The server is shutting down.");
    if (options.signal?.aborted) return failed("Aborted", "The client gave up before the program started.");

    let worker: Worker;
    try {
      worker = await this.ensureWorker();
    } catch (error) {
      return failed("WorkerStartError", (error as Error).message);
    }

    this.runSeq += 1;
    const runId = this.runSeq;
    worker.ref();

    return new Promise<ExecuteEnvelope>((resolve) => {
      const detach = () => {
        clearTimeout(timer);
        options.signal?.removeEventListener("abort", onAbort);
        worker.off("message", onMessage);
        worker.off("error", onError);
        worker.off("exit", onExit);
      };
      const finish = (envelope: ExecuteEnvelope) => {
        detach();
        worker.unref();
        resolve(clampEnvelope(envelope, maxOutputBytes));
      };
      const end = (kind: string, message: string) => {
        detach();
        void this.kill(worker).finally(() => resolve(clampEnvelope(failed(kind, message), maxOutputBytes)));
      };
      const onAbort = () => end("Aborted", "The client gave up on the program.");
      const onError = (error: Error) => end("WorkerError", error.message);
      const onExit = (code: number) => end("WorkerExited", `The worker exited (code ${code}).`);
      const onMessage = (message: WorkerOutbound) => {
        if (message.type === "result" && message.runId === runId) finish(message.envelope);
      };
      const timer = setTimeout(
        () => end("TimeoutExceeded", `Program exceeded its ${timeoutMs} ms time limit and was ended.`),
        timeoutMs + Math.min(200, Math.max(40, Math.floor(timeoutMs / 5))),
      );

      options.signal?.addEventListener("abort", onAbort, { once: true });
      worker.on("message", onMessage);
      worker.on("error", onError);
      worker.on("exit", onExit);
      const message: WorkerInbound = {
        code,
        config: this.config,
        deadlineMs: Date.now() + timeoutMs,
        maxOutputBytes,
        runId,
        timeoutMs,
        type: "run",
        ...(options.testSyncBlockMs === undefined ? {} : { testSyncBlockMs: options.testSyncBlockMs }),
      };
      worker.postMessage(message);
    });
  }
}
