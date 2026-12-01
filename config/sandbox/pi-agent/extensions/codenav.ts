/**
 * Code navigation tools: read one function instead of a whole file.
 *
 * Bonsai reads input at ~50 tokens/s on this Mac, so every token pi takes in costs time
 * (a 400-line file ~90 s, one function ~8 s). These tools call
 * /opt/codenav/codenav.py (mounted read-only from ~/git/pi-sandbox/codenav): Python via
 * ast, Kotlin and C# via a brace-matching scanner. Read-only, no shell.
 */
import { spawn } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const SCRIPT = "/opt/codenav/codenav.py";
const MAX_OUTPUT = 40_000;

function run(cwd: string, args: string[], signal?: AbortSignal): Promise<string> {
  return new Promise((resolve) => {
    const p = spawn("python3", [SCRIPT, ...args], { cwd, signal });
    let out = "";
    let err = "";
    p.stdout.on("data", (c: Buffer) => (out += c.toString()));
    p.stderr.on("data", (c: Buffer) => (err += c.toString()));
    p.on("error", (e) => resolve(`codenav failed: ${e.message}`));
    p.on("close", (code) => {
      if (code !== 0 && !out.trim()) return resolve(`codenav failed: ${err.trim() || `exit ${code}`}`);
      resolve(out.length > MAX_OUTPUT ? out.slice(0, MAX_OUTPUT) + "\n… (output cut; narrow the request)" : out.trimEnd());
    });
  });
}

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }], details: {} });

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "outline",
    label: "Outline",
    description:
      "List the functions and classes of one .py, .kt or .cs file with their line ranges (L<start>-<end>), " +
      "nested by class. Much cheaper than reading the file. Then read one item with show.",
    promptSnippet: "List a file's functions/classes with line ranges",
    promptGuidelines: [
      "Before reading a whole source file, run outline on it and read only the functions you need with show.",
    ],
    parameters: Type.Object({
      path: Type.String({ description: "File path relative to the repo, e.g. src/Api/Controllers/OrdersController.cs or src/components/Cart.tsx" }),
    }),
    async execute(_id, params, signal, _u, ctx) {
      return text(await run(ctx?.cwd ?? process.cwd(), ["outline", params.path], signal));
    },
  });

  pi.registerTool({
    name: "show",
    label: "Show",
    description:
      "Show the source of one function or class by name, with line numbers. Accepts Class.method " +
      "(e.g. OrdersService.placeOrder). Optional path limits the search to a file or folder.",
    promptSnippet: "Show one function/class by name (Class.method works)",
    promptGuidelines: ["Use show to read a single function instead of reading its whole file."],
    parameters: Type.Object({
      name: Type.String({ description: "Function or class name, or Class.method" }),
      path: Type.Optional(Type.String({ description: "File or folder to look in (default: whole repo)" })),
    }),
    async execute(_id, params, signal, _u, ctx) {
      return text(await run(ctx?.cwd ?? process.cwd(), ["show", params.name, params.path ?? ""], signal));
    },
  });

  pi.registerTool({
    name: "callers",
    label: "Callers",
    description:
      "Find where a function, class or constant is used, as file:line plus the enclosing function " +
      "(production code first, tests after). Optional path limits the search.",
    promptSnippet: "Find uses of a name, with the enclosing function",
    promptGuidelines: ["Use callers to see who calls a function before judging whether a bug can happen."],
    parameters: Type.Object({
      name: Type.String({ description: "Name to look for (whole word)" }),
      path: Type.Optional(Type.String({ description: "File or folder to look in (default: whole repo)" })),
    }),
    async execute(_id, params, signal, _u, ctx) {
      return text(await run(ctx?.cwd ?? process.cwd(), ["callers", params.name, params.path ?? ""], signal));
    },
  });
}
