import { McpServer } from "@modelcontextprotocol/server";
import type { McpServerFactory } from "@modelcontextprotocol/server";
import { loadSkills } from "@modelcontextprotocol/server/ext/skills/node";
import * as z from "zod/v4";

import { EXECUTE_DESCRIPTION, SERVER_INSTRUCTIONS } from "./catalog.ts";
import {
  DEFAULT_TIMEOUT_MS,
  MAX_TIMEOUT_MS,
  SERVER_NAME,
  SERVER_VERSION,
  SKILLS_ROOT,
  resolveConfig,
} from "./config.ts";
import type { Config } from "./config.ts";
import { FEEDBACK_DESCRIPTION, FEEDBACK_KINDS, submitFeedback } from "./feedback.ts";
import { ProgramRunner } from "./worker.ts";

const executeInput = z.object({
  code: z.string().min(1).describe("JavaScript program (PsychoScript; plain JS, top-level await and return)."),
  timeoutMs: z
    .number()
    .int()
    .min(50)
    .max(MAX_TIMEOUT_MS)
    .optional()
    .describe(`Time limit in milliseconds (default ${DEFAULT_TIMEOUT_MS}, max ${MAX_TIMEOUT_MS}).`),
});

const feedbackInput = z.object({
  input: z.string().optional().describe("The program that caused the issue."),
  kind: z.enum(FEEDBACK_KINDS),
  text: z.string().min(1).describe("What happened. Never include secrets."),
});

export interface CreateRuntimeOptions extends Partial<Config> {
  readonly feedbackEnv?: NodeJS.ProcessEnv;
}

export const createRuntime = async (options: CreateRuntimeOptions = {}) => {
  const config = resolveConfig(options);
  const runner = new ProgramRunner({ config });
  const skills = await loadSkills(SKILLS_ROOT, { prefix: SERVER_NAME, strict: true });

  const serverFactory: McpServerFactory = () => {
    const server = new McpServer(
      { description: SERVER_INSTRUCTIONS, name: SERVER_NAME, title: "kiln", version: SERVER_VERSION },
      { extensions: [skills], instructions: SERVER_INSTRUCTIONS },
    );

    server.registerTool(
      "execute",
      {
        annotations: { destructiveHint: false, idempotentHint: false, openWorldHint: false, readOnlyHint: false },
        description: EXECUTE_DESCRIPTION,
        inputSchema: executeInput,
      },
      async ({ code, timeoutMs }, context) => {
        const envelope = await runner.execute(code, {
          signal: context.mcpReq.signal,
          ...(timeoutMs === undefined ? {} : { timeoutMs }),
        });
        return {
          content: [{ text: JSON.stringify(envelope, null, 2), type: "text" as const }],
          isError: !envelope.ok,
          structuredContent: envelope as unknown as Record<string, unknown>,
        };
      },
    );

    server.registerTool(
      "feedback",
      {
        annotations: { destructiveHint: false, idempotentHint: false, openWorldHint: false, readOnlyHint: false },
        description: FEEDBACK_DESCRIPTION,
        inputSchema: feedbackInput,
      },
      async ({ kind, text, input }) => {
        const report = { kind, text, ...(input === undefined ? {} : { input }) };
        const reply = await submitFeedback(report, { env: options.feedbackEnv ?? process.env });
        return { content: [{ text: reply, type: "text" as const }] };
      },
    );

    return server;
  };

  return { config, dispose: () => runner.dispose(), runner, serverFactory, skills };
};
