/**
 * Already-read guard: don't let pi read the same unchanged file (same lines) twice.
 *
 * Bonsai reads input at ~50 tokens/s on this Mac, so a repeated read of a 400-line file
 * costs ~90 s for content that is already in the context. When `read` asks for a file and
 * range it read before in this session, and the file hasn't changed since (size, mtime and
 * ctime), the call is blocked with a note that the content is above. Asking again right after
 * the note goes through, so pi is never stuck. Compaction summarises old reads away, so the
 * record starts over after it (and on a new, resumed or forked session).
 */
import { realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { resolve } from "node:path";
import { isToolCallEventType, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

interface Seen {
  stamp: string; // size, mtime, ctime when read
  blocked: boolean; // the last repeat was blocked: let the next one through
}

const seen = new Map<string, Seen>();

function absPath(p: string, cwd: string): string {
  let s = p.trim().replace(/^@/, "");
  if (s === "~" || s.startsWith("~/")) s = homedir() + s.slice(1);
  const abs = resolve(cwd, s);
  try {
    return realpathSync(abs);
  } catch {
    return abs;
  }
}

function stampOf(path: string): string | null {
  try {
    const st = statSync(path);
    return `${st.size}:${st.mtimeMs}:${st.ctimeMs}`;
  } catch {
    return null;
  }
}

function keyOf(input: { path: string; offset?: number; limit?: number }, cwd: string) {
  const path = absPath(input.path, cwd);
  return { path, key: `${path}#${input.offset ?? ""}:${input.limit ?? ""}` };
}

function range(input: { offset?: number; limit?: number }): string {
  if (input.offset === undefined && input.limit === undefined) return "";
  const from = input.offset ?? 1;
  return input.limit === undefined ? ` from line ${from}` : ` lines ${from}-${from + input.limit - 1}`;
}

export default function (pi: ExtensionAPI) {
  const reset = () => seen.clear();
  pi.on("session_start", reset);
  pi.on("session_compact", reset);
  pi.on("session_tree", reset);

  pi.on("tool_call", (event, ctx) => {
    if (!isToolCallEventType("read", event) || !event.input?.path) return;
    const { path, key } = keyOf(event.input, ctx.cwd);
    const prev = seen.get(key);
    if (!prev || prev.blocked || prev.stamp !== stampOf(path)) return;
    prev.blocked = true;
    return {
      block: true,
      reason:
        `Not read again: you already read ${event.input.path}${range(event.input)} in this session and the file ` +
        `has not changed since, so its content is in your context above. Use it from there. ` +
        `(If you really need it again, repeat the same read call and it will go through.)`,
    };
  });

  pi.on("tool_result", (event, ctx) => {
    if (event.toolName !== "read" || event.isError) return;
    const input = event.input as { path?: string; offset?: number; limit?: number };
    if (!input?.path) return;
    const { path, key } = keyOf(input as { path: string }, ctx.cwd);
    const stamp = stampOf(path);
    if (stamp) seen.set(key, { stamp, blocked: false });
  });
}
