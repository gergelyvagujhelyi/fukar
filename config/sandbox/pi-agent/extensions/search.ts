/**
 * A `search` tool for gpt-oss:20b.
 *
 * The model keeps calling a tool named `search` with {path, query, max_results}
 * (13 failed calls in one session on 2026-11-25), so give it one with exactly
 * that shape. Runs ripgrep, read-only, no shell.
 */
import { spawn } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const DEFAULT_MAX = 50;
const HARD_MAX = 300;
const MAX_LINE = 300;

export function runSearch(
  cwd: string,
  params: { query: string; path?: string; max_results?: number; regex?: boolean },
  signal?: AbortSignal,
): Promise<string> {
  const max = Math.min(Math.max(1, Math.floor(params.max_results ?? DEFAULT_MAX)), HARD_MAX);
  const path = params.path && params.path.trim() ? params.path.trim() : ".";
  const args = ["-n", "--no-heading", "--color", "never", "--smart-case", "-g", "!.git"];
  if (!params.regex) args.push("--fixed-strings");
  args.push("--", params.query, path);

  return new Promise((resolve) => {
    const rg = spawn("rg", args, { cwd, signal });
    const lines: string[] = [];
    let total = 0;
    let buf = "";
    let err = "";
    rg.stdout.on("data", (chunk: Buffer) => {
      buf += chunk.toString();
      const parts = buf.split("\n");
      buf = parts.pop() ?? "";
      for (const line of parts) {
        total++;
        if (lines.length < max) lines.push(line.length > MAX_LINE ? line.slice(0, MAX_LINE) + " …" : line);
      }
    });
    rg.stderr.on("data", (chunk: Buffer) => (err += chunk.toString()));
    rg.on("error", (e) => resolve(`search failed: ${e.message}`));
    rg.on("close", (code) => {
      if (buf) {
        total++;
        if (lines.length < max) lines.push(buf.slice(0, MAX_LINE));
      }
      if (code === 2 && lines.length === 0) return resolve(`search failed: ${err.trim() || "rg error"}`);
      if (lines.length === 0) return resolve(`No matches for "${params.query}" in ${path}.`);
      const more = total > lines.length ? `\n(${total - lines.length} more matches not shown; narrow the path or raise max_results)` : "";
      resolve(lines.join("\n") + more);
    });
  });
}

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "search",
    label: "Search",
    description:
      "Search file contents under a path (ripgrep). Returns matching lines as file:line:text. " +
      "The query is a plain string unless regex is true. Case-insensitive unless the query has capitals.",
    promptSnippet: "Search file contents for a string (file:line:text results)",
    promptGuidelines: ["Use search to find where a name or string occurs before reading a file with read."],
    parameters: Type.Object({
      query: Type.String({ description: "Text to look for" }),
      path: Type.Optional(Type.String({ description: "File or folder to search, relative to the repo (default: whole repo)" })),
      max_results: Type.Optional(Type.Number({ description: `Max matching lines to return (default ${DEFAULT_MAX})` })),
      regex: Type.Optional(Type.Boolean({ description: "Treat query as a regular expression" })),
    }),
    async execute(_toolCallId, params, signal, _onUpdate, ctx) {
      const text = await runSearch(ctx?.cwd ?? process.cwd(), params, signal);
      return { content: [{ type: "text", text }], details: {} };
    },
  });
}
