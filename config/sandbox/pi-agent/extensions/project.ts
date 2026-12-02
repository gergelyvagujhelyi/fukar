/**
 * `project`: run the repository's tests, build or type check with the right command,
 * first time.
 *
 * Every wrong guess ("npm test" without a test script, dotnet test at a root with two .sln
 * files, jest flags on vitest) costs a turn, and at ~50 tokens/s each turn is minutes. This
 * tool finds the toolchain from the files (.NET: .sln/.slnx/.csproj; JavaScript/TypeScript:
 * package.json and its lockfile, Vitest or Jest; Python: pytest), builds the command, runs it
 * and returns the output squeezed (squeeze.ts), with the exact command and exit code on top,
 * as the rules ask for in a report. Anything it can't work out, it says so: then use bash.
 */
import { spawn } from "node:child_process";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { basename, dirname, extname, join, relative, resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Type } from "typebox";
import { saveRaw, squeezeForModel } from "./squeeze.ts";

type Action = "test" | "build" | "typecheck";
interface Plan {
  cmd: string[];
  cwd: string;
  note?: string;
}

const DEFAULT_TIMEOUT_MIN = 30;

const has = (dir: string, re: RegExp) => {
  try {
    return readdirSync(dir).filter((f) => re.test(f));
  } catch {
    return [];
  }
};
const isDir = (p: string) => {
  try {
    return statSync(p).isDirectory();
  } catch {
    return false;
  }
};

/** From `start` (a file or folder) up to `root`, the first folder where `test` finds something. */
function findUp(start: string, root: string, test: (dir: string) => boolean): string | null {
  let dir = isDir(start) ? start : dirname(start);
  for (;;) {
    if (test(dir)) return dir;
    if (dir === root || !dir.startsWith(root)) return null;
    dir = dirname(dir);
  }
}

const quote = (a: string) => (/^[\w@%+=:,./~-]+$/.test(a) ? a : `'${a.replace(/'/g, `'\\''`)}'`);

// ---------- .NET ----------
const DOTNET_PROJ = /\.(csproj|fsproj|vbproj)$/;
const DOTNET_SLN = /\.(sln|slnx)$/;

function planDotnet(action: Action, target: string, root: string, filter?: string): Plan | string {
  let where: string;
  let arg: string;
  if (!isDir(target) && (DOTNET_SLN.test(target) || DOTNET_PROJ.test(target))) {
    // a project or solution named directly
    where = dirname(target);
    arg = target.slice(where.length + 1);
  } else {
    // the project a file belongs to, or the solution/project in the folder asked for
    const found = findUp(target, root, (d) => has(d, DOTNET_PROJ).length > 0 || has(d, DOTNET_SLN).length > 0);
    if (!found) return "No .csproj, .fsproj or .sln found here or above.";
    where = found;
    const projs = has(where, DOTNET_PROJ);
    const slns = has(where, DOTNET_SLN);
    const here = relative(root, where) || ".";
    if (projs.length === 1) arg = projs[0];
    else if (slns.length === 1) arg = slns[0];
    else if (slns.length > 1) return `Several solutions in ${here}: ${slns.join(", ")}. Call project again with path set to one of them.`;
    else return `Several projects in ${here}: ${projs.join(", ")}. Call project again with path set to one of them.`;
  }
  const verb = action === "test" ? "test" : "build"; // the compiler is the type check
  const cmd = ["dotnet", verb, arg, "--nologo", "-v", "q"];
  // VSTest filter syntax: \ ( ) & | = ! ~ are escaped with a backslash, a comma as %2C
  const esc = (s: string) => s.replace(/[\\()&|=!~]/g, "\\$&").replace(/,/g, "%2C");
  // A test file: run the tests of the class named after it (the usual one class per file).
  const cls = action === "test" && /\.(cs|fs|vb)$/.test(target) ? basename(target).replace(/\.\w+$/, "") : "";
  const terms = [cls, filter].filter(Boolean).map((t) => `FullyQualifiedName~${esc(t!)}`);
  if (action === "test" && terms.length) cmd.push("--filter", terms.join("&"));
  const note = action === "typecheck" ? "For .NET the build is the type check."
    : cls ? `Ran the tests in ${cls} (the class named after the file); for the whole project, pass its folder or .csproj.` : undefined;
  return { cmd, cwd: where, note };
}

// ---------- JavaScript / TypeScript ----------
function packageManager(pkgDir: string, root: string): "pnpm" | "yarn" | "npm" {
  const lockDir = findUp(pkgDir, root, (d) =>
    ["pnpm-lock.yaml", "yarn.lock", "package-lock.json", "npm-shrinkwrap.json"].some((f) => existsSync(join(d, f))),
  );
  if (lockDir && existsSync(join(lockDir, "pnpm-lock.yaml"))) return "pnpm";
  if (lockDir && existsSync(join(lockDir, "yarn.lock"))) return "yarn";
  return "npm";
}

function planNode(action: Action, target: string, root: string, filter?: string): Plan | string {
  const pkgDir = findUp(target, root, (d) => existsSync(join(d, "package.json")));
  if (!pkgDir) return "No package.json found here or above.";
  let pkg: { scripts?: Record<string, string>; dependencies?: object; devDependencies?: object };
  try {
    pkg = JSON.parse(readFileSync(join(pkgDir, "package.json"), "utf-8"));
  } catch (e) {
    return `Can't read ${relative(root, join(pkgDir, "package.json"))}: ${(e as Error).message}`;
  }
  const scripts = pkg.scripts ?? {};
  const deps = { ...(pkg.dependencies ?? {}), ...(pkg.devDependencies ?? {}) } as Record<string, string>;
  const pm = packageManager(pkgDir, root);
  const run = (script: string, args: string[]) =>
    pm === "npm" ? ["npm", "run", "--silent", script, ...(args.length ? ["--", ...args] : [])] : [pm, script, ...args];

  if (action === "test") {
    const script = scripts.test ?? "";
    const noScript = !script || /no test specified/.test(script); // npm init's placeholder
    const runner = /\bvitest\b/.test(script) ? "vitest" : /\bjest\b|react-scripts test/.test(script) ? "jest"
      : noScript && deps.vitest ? "vitest" : noScript && deps.jest ? "jest" : null;
    const args: string[] = [];
    // a test file, or a folder below the package: Vitest and Jest both take it as a path filter
    if (target !== pkgDir) args.push(relative(pkgDir, target));
    if (filter) {
      if (runner) args.push("-t", filter);
      else return `Can't tell the test runner from the test script ("${script}"), so filter can't be passed. Run it with bash.`;
    }
    if (!noScript) return { cmd: run("test", args), cwd: pkgDir };
    if (runner === "vitest") return { cmd: ["npx", "--no", "vitest", "run", ...args], cwd: pkgDir };
    if (runner === "jest") return { cmd: ["npx", "--no", "jest", ...args], cwd: pkgDir };
    return `${relative(root, pkgDir) || "The root"} package.json has no test script and no Vitest or Jest. Look for the tests' package with the repo map.`;
  }
  if (action === "build") {
    if (scripts.build) return { cmd: run("build", []), cwd: pkgDir };
    return "package.json has no build script. For a type check use project(action: \"typecheck\").";
  }
  for (const s of ["typecheck", "type-check", "check-types", "tsc"]) if (scripts[s]) return { cmd: run(s, []), cwd: pkgDir };
  const tsDir = findUp(target, root, (d) => existsSync(join(d, "tsconfig.json")));
  if (!tsDir) return "No typecheck script and no tsconfig.json found here or above.";
  const refs = referencesOnly(join(tsDir, "tsconfig.json"));
  if (refs?.length) {
    // `"files": [], "references": [...]` (Vite's templates) gives tsc nothing to check: check each one
    const list = refs.map(quote).join(" ");
    const script = `s=0; for p in ${list}; do echo "== tsc --noEmit -p $p"; npx --no tsc --noEmit -p "$p" || s=1; done; exit $s`;
    return { cmd: ["sh", "-c", script], cwd: tsDir, note: "tsconfig.json only lists project references, so each referenced config is checked." };
  }
  return { cmd: ["npx", "--no", "tsc", "--noEmit", "-p", "tsconfig.json"], cwd: tsDir };
}

/** The referenced configs when a tsconfig.json has references and nothing of its own to check, else null. */
function referencesOnly(file: string): string[] | null {
  try {
    // tsconfig is JSON with comments and trailing commas; if this simple clean-up isn't enough, give up
    const text = readFileSync(file, "utf-8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "").replace(/,(\s*[}\]])/g, "$1");
    const c = JSON.parse(text) as { files?: unknown[]; include?: unknown[]; references?: { path?: string }[] };
    if (!c.references?.length || c.include !== undefined || (c.files !== undefined && c.files.length > 0)) return null;
    if (c.files === undefined) return null; // no files and no include: tsc checks the whole folder by default
    return c.references.map((r) => r.path).filter((p): p is string => typeof p === "string");
  } catch {
    return null;
  }
}

// ---------- Python ----------
function planPython(action: Action, target: string, root: string, filter?: string): Plan | string {
  if (action !== "test") return "For Python only action \"test\" (pytest) is supported; run other checks with bash.";
  const dir = findUp(target, root, (d) =>
    ["pytest.ini", "pyproject.toml", "setup.cfg", "tox.ini", "conftest.py"].some((f) => existsSync(join(d, f))),
  );
  if (!dir) return "No pytest.ini, pyproject.toml, setup.cfg, tox.ini or conftest.py found here or above.";
  const cmd = ["python3", "-m", "pytest", "-q", "-p", "no:cacheprovider"];
  if (target !== dir) cmd.push(relative(dir, target));
  if (filter) cmd.push("-k", filter);
  return { cmd, cwd: dir };
}

function plan(action: Action, target: string, root: string, filter?: string): Plan | string {
  const ext = extname(target);
  const near = (re: RegExp) => findUp(target, root, (d) => has(d, re).length > 0);
  // The file's own language first, then whatever is closest.
  if ([".cs", ".fs", ".vb", ".csproj", ".fsproj", ".sln", ".slnx"].includes(ext)) return planDotnet(action, target, root, filter);
  if ([".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs", ".mts", ".cts", ".vue", ".svelte"].includes(ext)) return planNode(action, target, root, filter);
  if (ext === ".py") return planPython(action, target, root, filter);
  const found = [
    { dir: near(/\.(csproj|fsproj|vbproj|sln|slnx)$/), f: planDotnet },
    { dir: near(/^package\.json$/), f: planNode },
    { dir: near(/^(pytest\.ini|conftest\.py|pyproject\.toml|setup\.cfg|tox\.ini)$/), f: planPython },
  ].filter((c) => c.dir).sort((a, b) => b.dir!.length - a.dir!.length); // deepest first
  if (!found.length) return "No .NET, JavaScript/TypeScript or pytest project found here or above. Run the checks with bash.";
  return found[0].f(action, target, root, filter);
}

const OUT_HALF = 32 * 1024 * 1024; // keep the first and the last 32 MB of output
const DRAIN_MS = 2000; // after the command exits, wait this long for the rest of its output

interface Ran {
  out: string;
  code: number | null;
  why?: string; // set when the run did not finish by itself: timeout, Esc, kill, could not start
  leftover?: boolean; // something it started was still running after it exited, and was stopped
  droppedMB?: number; // output past the first and last 32 MB that was not kept
  secs: number;
}

function runCmd(p: Plan, timeoutMs: number, signal?: AbortSignal): Promise<Ran> {
  const t0 = Date.now();
  if (signal?.aborted) return Promise.resolve({ out: "", code: null, why: "stopped (Esc) before it started", secs: 0 });
  return new Promise((done) => {
    const child = spawn(p.cmd[0], p.cmd.slice(1), {
      cwd: p.cwd,
      detached: true, // own process group: a timeout or Esc stops test hosts and build servers too
      env: { ...process.env, CI: "true", MSBUILDDISABLENODEREUSE: "1", DOTNET_CLI_TELEMETRY_OPTOUT: "1", FORCE_COLOR: "0", NO_COLOR: "1" },
      stdio: ["ignore", "pipe", "pipe"],
    });
    let head = ""; // the first OUT_HALF of the output
    let tail = ""; // the rest, cut to the last OUT_HALF when it grows past twice that
    let dropped = 0;
    let why: string | undefined;
    let code: number | null = null;
    let leftover = false;
    let finished = false;
    let drain: NodeJS.Timeout | undefined;
    // decode per stream, so a character split between two chunks stays whole
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    const add = (c: string) => {
      if (head.length < OUT_HALF) {
        const room = OUT_HALF - head.length;
        head += c.slice(0, room);
        c = c.slice(room);
      }
      if (!c) return;
      tail += c;
      if (tail.length > 2 * OUT_HALF) {
        dropped += tail.length - OUT_HALF;
        tail = tail.slice(-OUT_HALF);
      }
    };
    const output = () =>
      dropped ? `${head}\n\n… ${Math.round(dropped / 1048576)} MB of output left out here (too long to keep) …\n\n${tail}` : head + tail;
    child.stdout.on("data", add);
    child.stderr.on("data", add);
    const killGroup = (sig: NodeJS.Signals) => {
      try { process.kill(-child.pid!, sig); } catch {}
    };
    const stop = (reason: string) => {
      why ??= reason;
      killGroup("SIGTERM");
      setTimeout(() => killGroup("SIGKILL"), 5000).unref();
    };
    const timer = setTimeout(() => stop(`timed out after ${Math.round(timeoutMs / 60000)} min`), timeoutMs);
    const onAbort = () => stop("stopped (Esc)");
    signal?.addEventListener("abort", onAbort, { once: true });
    const finish = () => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      clearTimeout(drain);
      signal?.removeEventListener("abort", onAbort);
      done({ out: output(), code, why, leftover, droppedMB: dropped ? Math.round(dropped / 1048576) : undefined, secs: Math.round((Date.now() - t0) / 1000) });
    };
    child.on("error", (e) => {
      why ??= `could not start: ${e.message}`;
      if (child.pid === undefined) finish();
    });
    // 'close' waits for everyone holding the output pipes, including background processes the
    // command left running (a build server, a watcher, a stray test worker): finish when the
    // command itself exits, give the output a moment, then stop whatever is left.
    child.on("exit", (c, sig) => {
      code = c;
      if (sig && !why) why = sig === "SIGKILL" ? "was killed (SIGKILL: out of memory?)" : `was killed (${sig})`;
      drain = setTimeout(() => {
        leftover = true;
        killGroup("SIGKILL");
        child.stdout.destroy();
        child.stderr.destroy();
        finish();
      }, DRAIN_MS);
    });
    child.on("close", finish); // all output read (or 'exit' never came)
  });
}

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "project",
    label: "Project",
    description:
      "Run the repository's tests, build or type check with the right command: it finds the toolchain " +
      "(.NET, JavaScript/TypeScript with npm/pnpm/yarn and Vitest/Jest, Python pytest) and the package manager, " +
      "runs it and returns shortened output (passing tests, repeated warnings and library stack frames left out; " +
      "the raw output is saved) with the exact command and exit code on top. path: a test file, project folder, " +
      ".csproj or .sln (default: the repository). filter: a test name or part of one.",
    promptSnippet: "Run tests / build / type check with the right command (shortened output)",
    promptGuidelines: [
      "Use project(action: \"test\") to run tests instead of guessing the test command in bash; pass path to run one test file or project and filter to run tests by name.",
      "The first line of a project result is the exact command that ran: quote it with its output when a report needs the command.",
    ],
    parameters: Type.Object({
      action: StringEnum(["test", "build", "typecheck"] as const),
      path: Type.Optional(Type.String({ description: "Test file, folder, .csproj or .sln, relative to the repository (default: the repository)" })),
      filter: Type.Optional(Type.String({ description: "Run only tests whose name contains this (test only)" })),
      timeout_minutes: Type.Optional(Type.Number({ description: `Stop after this many minutes (default ${DEFAULT_TIMEOUT_MIN}; a first .NET build restores packages and takes minutes)` })),
    }),
    async execute(id, params, signal, _u, ctx) {
      const root = ctx?.cwd ?? process.cwd();
      const target = resolve(root, (params.path ?? ".").replace(/^@/, ""));
      const text = (t: string) => ({ content: [{ type: "text" as const, text: t }], details: {}, isError: true });
      if (!existsSync(target)) return text(`No such file or folder: ${params.path}`);
      if (target !== root && !target.startsWith(root + "/")) return text(`path must be inside the repository (${root}).`);
      const p = plan(params.action, target, root, params.filter);
      if (typeof p === "string") return text(p);

      const minutes = Math.min(Math.max(params.timeout_minutes ?? DEFAULT_TIMEOUT_MIN, 1), 120);
      const r = await runCmd(p, minutes * 60_000, signal);
      const command = `$ cd ${quote(p.cwd)} && ${p.cmd.map(quote).join(" ")}`;
      const rawPath = saveRaw(id, `${command}\n${r.out}`);
      const status = r.why ? `Command ${r.why}` : `Command exited with code ${r.code} (${r.secs} s)`;
      const result = r.code === 0 && !r.why ? "OK" : "FAILED";
      const body = squeezeForModel(r.out.trimEnd() || "(no output)", rawPath);
      const left = (r.leftover ? "\n(A process it started was still running after it exited; it was stopped.)" : "") +
        (r.droppedMB ? `\n(The output was too long to keep whole: ${r.droppedMB} MB in the middle was not kept.)` : "");
      return {
        content: [{ type: "text" as const, text: `${command}\n${p.note ? p.note + "\n" : ""}\n${body}\n\n${status}: ${result}${left}` }],
        details: { command, exitCode: r.code, seconds: r.secs, rawPath },
        isError: result !== "OK",
      };
    },
  });
}
