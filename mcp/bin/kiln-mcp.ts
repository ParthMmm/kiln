#!/usr/bin/env node
import { createServer } from "node:http";
import { Readable } from "node:stream";

import { createMcpHandler } from "@modelcontextprotocol/server";
import { serveStdio } from "@modelcontextprotocol/server/stdio";

import { SERVER_NAME, SERVER_VERSION } from "../src/config.ts";
import { createRuntime } from "../src/server.ts";

const USAGE = [
  `kiln-mcp ${SERVER_VERSION}`,
  "",
  "Usage:",
  "  kiln-mcp                    Serve MCP over stdio (tools: execute, feedback)",
  "  kiln-mcp --http [PORT]      Serve Streamable HTTP on 127.0.0.1:PORT (default 9522)",
  "  kiln-mcp --version",
  "  kiln-mcp --help",
  "",
  "Environment:",
  "  KILN_MCP_KILN         kiln binary (default ~/.local/bin/kiln)",
  "  KILN_MCP_KILN_DIR     kiln data folder (default ~/.local/share/kiln)",
  "  KILN_MCP_SPRITE       spritekiln binary (default ../spritekiln/bin/spritekiln or PATH)",
  "  SPRITEKILN_BIN        spritekiln binary when KILN_MCP_SPRITE is unset",
  "  KILN_MCP_REVIEW       review binary (default ~/.local/bin/review)",
  "  KILN_MCP_HOME         cache/work folder (default ~/.cache/kiln-mcp)",
  "  KILN_MCP_ROOTS        colon-separated allowed path roots",
  "  KILN_MCP_PIECES_DIR   piece folder root (default ~/.local/share/pieces)",
  "  KILN_MCP_CREATIVE_DIR creative store root (default ~/.local/share/creative)",
].join("\n");

const parseHttpPort = (args: readonly string[]): number | undefined => {
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i]!;
    if (arg === "--http" || arg === "http") {
      const next = args[i + 1];
      if (next !== undefined && /^\d+$/u.test(next)) return Number(next);
      return Number(process.env.KILN_MCP_PORT ?? "9522");
    }
    if (arg.startsWith("--http=")) return Number(arg.slice("--http=".length));
    if (arg === "--port" && args[i + 1] !== undefined) return Number(args[i + 1]);
  }
  return undefined;
};

const argument = process.argv[2];

if (argument === "--version" || argument === "-v") {
  console.log(`kiln-mcp ${SERVER_VERSION}`);
} else if (argument === "--help" || argument === "-h") {
  console.log(USAGE);
} else {
  const httpPort = parseHttpPort(process.argv.slice(2));
  if (httpPort !== undefined) {
    if (!Number.isInteger(httpPort) || httpPort <= 0 || httpPort > 65535) {
      console.error("kiln-mcp: --http needs a port between 1 and 65535");
      process.exitCode = 2;
    } else {
      const runtime = await createRuntime();
      const handler = createMcpHandler(runtime.serverFactory, {
        legacy: "stateless",
        onerror: (error) => console.error(`[kiln-mcp] ${error.message}`),
      });
      const server = createServer(async (req, res) => {
        try {
          const url = new URL(req.url ?? "/", `http://127.0.0.1:${httpPort}`);
          if (url.pathname === "/health") {
            res.writeHead(200, { "content-type": "application/json" });
            res.end(JSON.stringify({ name: SERVER_NAME, ok: true, version: SERVER_VERSION }));
            return;
          }
          const headers = new Headers();
          for (const [key, value] of Object.entries(req.headers)) {
            if (Array.isArray(value)) for (const one of value) headers.append(key, one);
            else if (value !== undefined) headers.set(key, value);
          }
          let body: Buffer | undefined;
          if (req.method !== "GET" && req.method !== "HEAD") {
            body = await new Promise<Buffer>((resolve, reject) => {
              const chunks: Buffer[] = [];
              req.on("data", (chunk: Buffer) => chunks.push(Buffer.from(chunk)));
              req.on("end", () => resolve(Buffer.concat(chunks)));
              req.on("error", reject);
            });
          }
          const request = new Request(`http://127.0.0.1:${httpPort}${url.pathname}${url.search}`, {
            method: req.method,
            headers,
            ...(body !== undefined && body.length > 0 ? { body } : {}),
          });
          const response = await handler.fetch(request);
          const outHeaders: Record<string, string | string[]> = {};
          response.headers.forEach((value, key) => {
            outHeaders[key] = value;
          });
          res.writeHead(response.status, outHeaders);
          if (response.body !== null) {
            Readable.fromWeb(response.body as Parameters<typeof Readable.fromWeb>[0]).pipe(res);
          } else {
            res.end();
          }
        } catch (error) {
          if (!res.headersSent) res.writeHead(500, { "content-type": "application/json" });
          res.end(JSON.stringify({ error: error instanceof Error ? error.message : String(error) }));
        }
      });
      await new Promise<void>((resolve) => server.listen(httpPort, "127.0.0.1", resolve));
      console.error(`kiln-mcp ${SERVER_VERSION} listening on http://127.0.0.1:${httpPort}/mcp`);
      const shutdown = async () => {
        server.close();
        await handler.close().catch(() => {});
        await runtime.dispose().catch(() => {});
        process.exit(0);
      };
      process.on("SIGINT", () => void shutdown());
      process.on("SIGTERM", () => void shutdown());
    }
  } else if (argument !== undefined && argument !== "stdio") {
    console.error(`Unknown argument: ${argument}\n\n${USAGE}`);
    process.exitCode = 2;
  } else {
    const runtime = await createRuntime();
    const handle = serveStdio(runtime.serverFactory, {
      onerror: (error) => console.error(`[kiln-mcp] ${error.message}`),
    });
    const shutdown = async () => {
      await handle.close().catch(() => {});
      await runtime.dispose().catch(() => {});
      process.exit(0);
    };
    process.on("SIGINT", () => void shutdown());
    process.on("SIGTERM", () => void shutdown());
    process.stdin.on("end", () => void shutdown());
    process.stdin.on("close", () => void shutdown());
    process.stdout.on("error", () => void shutdown());
  }
}
