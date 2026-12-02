/**
 * Shorter command output: squeeze what `bash` returns before the model reads it.
 *
 * Bonsai reads input at ~50 tokens/s on this Mac, and build and test output is long:
 * restore chatter, every compiler warning twice (dotnet prints them again in its summary),
 * stack frames deep into the framework, a line per passing test, colour codes, progress
 * redraws. squeeze() removes those and keeps what a bug hunt needs: errors, failing tests
 * with their messages, the project's own stack frames, the summary, the exit status.
 * The raw output is saved to /tmp/pi-out/ and the note at the end names the file, so nothing
 * is lost: pi can read it with offset/limit. Short output (under 40 lines) only loses colour
 * codes and progress redraws. project.ts uses the same squeeze() for its own output.
 */
import { mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { DEFAULT_MAX_BYTES, DEFAULT_MAX_LINES, truncateTail, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

const MIN_LINES = 40; // shorter output is left as it is (apart from colours and redraws)
const MAX_WARNINGS = 25; // distinct warnings kept; the rest are counted by code
const MAX_OWN_FRAMES = 8; // stack frames from the project's code kept per stack trace
const PASS_RUN_KEEP = 2; // passing-test lines kept from a long run of them
const RAW_DIR = "/tmp/pi-out";
const MAX_FULL_READ = 8 * 1024 * 1024; // re-read pi's full-output file only up to this size

const ANSI = /\x1b\[[0-9;?]*[ -\/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[=>]/g;

const NOISE: RegExp[] = [
  /^\s*Determining projects to restore\.\.\.\s*$/,
  /^\s*All projects are up-to-date for restore\.\s*$/,
  /^\s*Restored .+\(in [\d.,]+ m?s\)\.\s*$/,
  /^\s*Restore complete \([\d.,]+s\)\s*$/,
  /^\s*Workload updates are available\./,
  /^\s*\d{1,3}%\s*$/,
];
const NPM_DEPRECATED = /^npm (?:warn|WARN) deprecated /;
const WARNING = /\b(?:warning|warn)\s+([A-Z]{1,10}\d{2,6})\b/i;
const FRAME = /^\s+(?:at\s+\S|---\s*End of (?:inner exception )?stack trace)/;
// Frames that are not the project's own code: runtime, framework, test runner, packages.
// Only "(<anonymous>)" as the location: "at Object.<anonymous> (/work/x.test.ts:4:15)" is
// Jest's frame for the test itself.
const LIBRARY_FRAME =
  /node_modules|node:internal|\(node:|\(<anonymous>\)|\bat(?:System|Microsoft|Xunit|NUnit|MSTest|Castle|Moq|FluentAssertions|Shouldly)\.|---\s*End of/;
const WARNINGS_HERE = "\u0000warnings";
const DEPRECATED_HERE = "\u0000deprecated";
const PASSING = /^\s*(?:[✓√✔]\s|PASS\s|Passed\s+\S)/;

export interface Squeezed {
  text: string;
  before: number; // lines in
  after: number; // lines out
  notes: string[]; // what was removed, for the footer
}

/** Remove colour codes and progress redraws (text before a carriage return). */
function clean(text: string): string[] {
  return text
    .replace(ANSI, "")
    .split("\n")
    .map((l) => {
      const s = l.endsWith("\r") ? l.slice(0, -1) : l;
      if (!s.includes("\r")) return s;
      const parts = s.split("\r").filter((p) => p.trim() !== "");
      return parts.length ? parts[parts.length - 1] : "";
    });
}

export function squeeze(text: string): Squeezed {
  const lines = clean(text);
  const before = lines.length;
  if (before < MIN_LINES) return { text: lines.join("\n"), before, after: before, notes: [] };

  const notes: string[] = [];
  let noise = 0;
  let deprecated = 0;
  let dupWarnings = 0;
  const warningSeen = new Set<string>();
  const extraWarnings = new Map<string, number>();
  let framesCut = 0;
  let passingCut = 0;
  let repeatsCut = 0;

  // 1. Line by line: noise, deprecation notices, repeated and excess warnings.
  const kept: string[] = [];
  for (const line of lines) {
    if (NOISE.some((r) => r.test(line))) { noise++; continue; }
    if (NPM_DEPRECATED.test(line)) {
      if (deprecated++ === 0) kept.push(DEPRECATED_HERE);
      continue;
    }
    const w = line.match(WARNING);
    if (w) {
      // dotnet appends " [/path/Project.csproj]" and repeats every warning in its summary
      const key = line.replace(/\s+\[[^\]]+\]\s*$/, "").trim();
      if (warningSeen.has(key)) { dupWarnings++; continue; }
      warningSeen.add(key);
      if (warningSeen.size > MAX_WARNINGS) {
        const code = w[1].toUpperCase();
        if (extraWarnings.size === 0) kept.push(WARNINGS_HERE);
        extraWarnings.set(code, (extraWarnings.get(code) ?? 0) + 1);
        continue;
      }
    }
    kept.push(line);
  }

  // 2. Runs: stack frames, passing tests, identical lines, blank lines.
  const out: string[] = [];
  for (let i = 0; i < kept.length; ) {
    const line = kept[i];
    if (FRAME.test(line)) {
      let j = i;
      while (j < kept.length && FRAME.test(kept[j])) j++;
      const run = kept.slice(i, j);
      if (run.length <= 4) out.push(...run);
      else {
        const indent = run[0].match(/^\s*/)?.[0] ?? "   ";
        let own = 0;
        let gap = 0;
        const flush = () => {
          if (gap) out.push(`${indent}… ${gap} stack frames (runtime, framework, packages)`);
          framesCut += gap;
          gap = 0;
        };
        run.forEach((f, k) => {
          if (k === 0 || (own < MAX_OWN_FRAMES && !LIBRARY_FRAME.test(f))) {
            if (k > 0) own++;
            flush();
            out.push(f);
          } else gap++;
        });
        flush();
      }
      i = j;
      continue;
    }
    if (PASSING.test(line)) {
      let j = i;
      while (j < kept.length && PASSING.test(kept[j])) j++;
      const n = j - i;
      if (n > PASS_RUN_KEEP + 3) {
        out.push(...kept.slice(i, i + PASS_RUN_KEEP), `  … ${n - PASS_RUN_KEEP} more passing (names left out)`);
        passingCut += n - PASS_RUN_KEEP;
      } else out.push(...kept.slice(i, j));
      i = j;
      continue;
    }
    let j = i + 1;
    while (j < kept.length && kept[j] === line) j++;
    const n = j - i;
    if (line.trim() === "") out.push("");
    else if (n >= 3) { out.push(line, `  (the line above ${n - 1} more times)`); repeatsCut += n - 2; }
    else out.push(...kept.slice(i, j));
    i = j;
  }

  const total = [...extraWarnings.values()].reduce((a, b) => a + b, 0);
  const byCode = [...extraWarnings.entries()].sort((a, b) => b[1] - a[1]).map(([c, k]) => `${c} ×${k}`).join(", ");
  for (let k = 0; k < out.length; k++) {
    if (out[k] === WARNINGS_HERE) out[k] = `… ${total} more distinct warnings (left out): ${byCode}`;
    else if (out[k] === DEPRECATED_HERE) out[k] = `… ${deprecated} "npm warn deprecated" lines (left out)`;
  }

  if (noise) notes.push(`${noise} restore/progress lines`);
  if (dupWarnings) notes.push(`${dupWarnings} repeated warnings`);
  if (extraWarnings.size) notes.push(`${total} warnings past the first ${MAX_WARNINGS}, counted by code`);
  if (framesCut) notes.push(`${framesCut} library stack frames`);
  if (passingCut) notes.push(`${passingCut} passing-test lines`);
  if (repeatsCut) notes.push(`${repeatsCut} repeated lines`);
  if (deprecated) notes.push(`${deprecated} deprecation notices`);

  return { text: out.join("\n"), before, after: out.length, notes };
}

/** Save raw output so a squeezed or cut result can point at it. Returns the path, or null. */
export function saveRaw(id: string, text: string): string | null {
  try {
    mkdirSync(RAW_DIR, { recursive: true });
    const path = `${RAW_DIR}/${id.replace(/[^A-Za-z0-9_-]/g, "_")}.log`;
    writeFileSync(path, text);
    return path;
  } catch {
    return null;
  }
}

/** squeeze(), then keep the last 2000 lines / 50KB, with one note saying what happened. */
export function squeezeForModel(raw: string, rawPath: string | null, alreadyCut = false): string {
  const s = squeeze(raw);
  const t = truncateTail(s.text.trimEnd(), { maxLines: DEFAULT_MAX_LINES, maxBytes: DEFAULT_MAX_BYTES });
  const parts: string[] = [];
  if (alreadyCut) parts.push("too long to show whole: this is its end");
  if (s.notes.length) parts.push(`shortened from ${s.before} to ${s.after} lines (left out: ${s.notes.join(", ")})`);
  if (t.truncated) parts.push(`only the last ${t.outputLines} of ${t.totalLines} lines shown`);
  if (!parts.length) return t.content;
  const where = rawPath ? ` Raw output: ${rawPath} (read it with offset/limit if you need what was left out).` : "";
  return `${t.content}\n\n[Output ${parts.join("; ")}.${where}]`;
}

const STATUS = /\n\n(Command (?:exited with code -?\d+|aborted|terminated without an exit code|timed out after [^\n]*))\s*$/;
const PI_CUT = /\n\n\[Showing [^\]\n]*Full output: ([^\]\n]+)\]\s*$/;

export default function (pi: ExtensionAPI) {
  pi.on("tool_result", (event) => {
    if (event.toolName !== "bash") return;
    const part = event.content?.find((c) => c.type === "text") as { type: "text"; text: string } | undefined;
    if (!part || !part.text) return;

    let body = part.text;
    const status = body.match(STATUS);
    if (status) body = body.slice(0, status.index);
    // pi kept only the tail and saved everything: squeeze everything instead, so the start
    // (often the first error) isn't lost.
    let rawPath: string | null = null;
    let alreadyCut = false;
    const cut = body.match(PI_CUT);
    if (cut) {
      const full = cut[1].trim();
      rawPath = full;
      try {
        if (statSync(full).size > MAX_FULL_READ) throw new Error("too big");
        body = readFileSync(full, "utf-8");
      } catch {
        body = body.slice(0, cut.index);
        alreadyCut = true;
      }
    }
    const cleaned = squeeze(body);
    if (!cut && cleaned.notes.length === 0 && cleaned.text === body) return; // nothing to do
    if (!rawPath && cleaned.notes.length) rawPath = saveRaw(event.toolCallId, body);
    const text = squeezeForModel(body, rawPath, alreadyCut) + (status ? `\n\n${status[1]}` : "");
    return {
      content: event.content.map((c) => (c === part ? { type: "text" as const, text } : c)),
      structuredContent: event.structuredContent,
    };
  });
}
