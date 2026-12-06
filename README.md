# fukar: a frugal local coding agent

*Fukar* is Hungarian for stingy: no API bills, no cloud, everything on a 24 GB Mac.

How to run a coding agent ([pi](https://pi.dev), or [SoulForge](https://github.com/proxysoul/soulforge)
instead) with a local model on an Apple Silicon Mac with 24 GB of memory, sandboxed so it
can't touch the rest of the Mac, and use it to hunt bugs in real repositories: a .NET backend
or a TypeScript frontend, each through a profile. Set up and measured on an M4 MacBook Air
(24 GB) in November 2026.

- **[`SETUP-MACOS.md`](SETUP-MACOS.md): step by step, from a new Mac to pi reviewing your
  repository.** Start here.
- `README.md`: how it works and why: measurements, the model, the sandbox's design,
  the profiles, pi's configuration, SoulForge as the other agent (section 5a).
- `config/`: copies of every config file and script (refresh with
  `scripts/sync-config.sh`). The live setup runs from `~/git/pi-sandbox`,
  `~/bonsai` and `~/.pi/agent`.
- [`config/opencode/opencode.jsonc`](config/opencode/opencode.jsonc): Bonsai for
  [OpenCode](https://opencode.ai), run on the Mac without the sandbox; how to set it up is
  in the file.

---

## 1. What a 24 GB Mac can do (measured on a base M4)

**Memory.** What has to fit in the 24 GB:

| | Memory |
|---|---|
| **Model server** (measured) | **11.3 GB** |
| &nbsp;&nbsp;of which: model weights (Ternary Bonsai 2.5 27B, PQ2_0) | 7.2 GB |
| &nbsp;&nbsp;of which: context cache, 128k tokens, 8-bit | ~4 GB |
| **Docker Desktop VM** (sandbox + builds) | **4 GB** (cap) |
| **Together** | **~15.3 GB** |
| macOS and apps | the rest, ~8.7 GB |

The model server also has to fit in the GPU's share: macOS lets the GPU use about 16 GB
of the 24 GB, and 11.3 GB does.

It fits, but it's tight: with Docker's VM at 8 GB macOS used 5.5 GB of swap, so the VM
is now capped at 4 GB. Two things to know:
- **Docker's VM doesn't give memory back.** After a big build it held 4.1 GB on the Mac
  while only 381 MB were in use inside it, even after dropping its caches. It keeps what
  it once used until Docker Desktop restarts, so the cap is what it really costs.
- **The model server never unloads by itself.** Stop it when the agent isn't working.

**Speed** (Bonsai 2.5 27B, PrismML's llama.cpp, Metal, base M4):

| | Fresh context | At ~70k tokens of context |
|---|---|---|
| Writing (generation) | 10.5–11 tokens/s | ~5 tokens/s |
| Reading input (prompt processing) | 46–53 tokens/s | ~22 tokens/s |

**Reading is the bottleneck.** A dense 27B model on the base M4's 10-core GPU
tops out around here; batch size made no difference. A 400-line source file
(~4,500 tokens) costs ~90 s to read. Filling 128k from scratch would take
~45 minutes. The server caches earlier input, so each step only reads what's
new. Everything in section 6 exists to make the agent read less. A Pro or Max chip
reads faster; the memory budget stays the same at 24 GB.

Not measured: whether the fanless Air throttles over hours-long runs.

---

## 2. Choosing the model

| Model | Fits in 24 GB? | Result |
|---|---|---|
| gpt-oss:20b (Ollama, 64k) | yes, ~14 GB | 14.5 tokens/s, but poor at bug hunting: false positives, "fixed" code it was told not to touch, claimed test runs it never did, called tools that don't exist, stopped mid-task. Replaced. |
| Qwen3.8 27B (Ollama/GGUF) | no at useful sizes: Ollama's builds are ≥18 GB; a 3-bit build (13.1 GB) plus 100k+ context goes past the GPU limit | not tried |
| **Ternary Bonsai 2.5 27B** (PrismML, Qwen3.8 27B at ~2 bit, Apache 2.0) | **yes, 11.3 GB at 128k** | careful: tests its own suspicions and drops false ones, runs the tests first, never claimed a run it didn't do. Slower to read. One glitch: it repeatedly dropped a dot in a qualified name (`module.ClassName`), for over an hour; having it import the name directly worked around it. |

Bonsai's PQ2_0 file (the Apple Silicon one) needs PrismML's llama.cpp: stock
llama.cpp and Ollama can't run it. Its Q2_0 file runs on stock llama.cpp b11556+
(untested here, and PrismML recommends PQ2_0 for Apple Silicon).

---

## 3. The model server

```sh
mkdir -p ~/bonsai/models ~/bonsai/logs ~/bonsai/dl
cd ~/bonsai/dl
# PrismML's llama.cpp, prebuilt for Apple Silicon (check the checksum on the release page)
curl -fLO https://github.com/PrismML-Eng/llama.cpp/releases/download/prism-b12178-03ec600/llama-prism-b12178-03ec600-bin-macos-arm64.tar.gz
shasum -a 256 llama-prism-b12178-03ec600-bin-macos-arm64.tar.gz
#   94d791a4ad9d6ea0c9884929830352397af8274ca107afab497b1de0147bf99b
cd ~/bonsai && tar -xzf dl/llama-prism-*-macos-arm64.tar.gz && ln -sfn llama-prism-b12178-03ec600 bin

# The model (7.25 GB)
cd ~/bonsai/models
curl -fL -C - -o Ternary-Bonsai-2.5-27B-PQ2_0.gguf \
  https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-PQ2_0.gguf
shasum -a 256 Ternary-Bonsai-2.5-27B-PQ2_0.gguf
#   103a11c94324029d8bae3f8152f30bba414730064cfb77438f8589db72e1aa85

cp config/model-server/bonsai.sh ~/bonsai/ && chmod +x ~/bonsai/bonsai.sh
~/bonsai/bonsai.sh start      # loads in ~7 s; also: stop | restart | status | log
```

What `bonsai.sh` sets, and why:
- `--host 127.0.0.1 --port 8080`: this Mac only; OpenAI-compatible API at `/v1`.
- `-c 131072 -ctk q8_0 -ctv q8_0`: 128k context with an 8-bit cache (~4 GB instead of ~8).
- `-np 1 --cache-ram 0`: one slot, so the whole context is one conversation, and no extra
  RAM prompt cache (default 8 GB).
- `--temp 1.0 --top-p 0.95 --top-k 20 --min-p 0`: PrismML's thinking-mode sampling. Pass
  `--min-p 0` explicitly: llama.cpp otherwise uses 0.05.
- `--reasoning-effort-allow medium,xhigh --reasoning-effort-fallback xhigh`: Bonsai's
  template only knows `medium` and `xhigh`; other values would be an HTTP 500.
- `--reasoning-max-tokens-floor 16384`: room for thinking when a client asks for less.
- `--reasoning-budget 4000` + `--reasoning-budget-message "Thinking time is up. Act now: …"`:
  each reply thinks at most 4000 tokens (~6 min at ~11 tokens/s), then the model is told
  to act. Without it, single thinking stretches ran 9–13 minutes, often in circles.
  Tested: a hard counting question at xhigh stopped thinking at 4,024 tokens, then
  answered correctly (1854, checked by brute force), 527 s in all.

The server never unloads the model by itself (Ollama did): `bonsai.sh stop` frees
the memory. Restarting empties its cache.

---

## 4. The sandbox

The agent runs in Docker and can only see a clone of one repository and a few folders.
The design, from the problems it solves:

- **pi directly on the Mac** killed Ollama and removed its login item when asked how to
  stop it. **A first Docker version** could reach every localhost port on the Mac (adb
  included, so a connected test phone) and the whole internet, including the project's
  production servers.
- **Network:** an internal Docker network (`pi-internal`) with no route out. Two small
  containers are the only bridges:
  - `pi-llama-proxy` (socat): the model server's port 8080 only, as `llama.internal`.
  - `pi-egress-proxy` (tinyproxy): HTTP(S) to package servers only, listed in the
    profile's `allow.txt` (.NET: nuget.org; TypeScript: the npm and yarn registries).
    GitHub, the project's servers, the Mac and the LAN are refused. Tested both ways.
- **Files:** in review mode pi can't change the clone: it's mounted read-only (the model
  ignored "don't modify" rules within minutes), or, when builds and installs must write
  into it (`bin/`, `obj/`, `node_modules/`), pi works on a throwaway copy inside the
  container. Write mode (`PI_WRITE=1`) makes the clone writable but keeps `.git`
  read-only. Reports go to `out/<profile>/`.
- **Profiles** (section 4a): which repository, which image and tools, which package
  servers. One per repository.

Setup (an Apple Silicon Mac with 24 GB and Docker Desktop; section 3 done):
```sh
mkdir -p ~/git/pi-sandbox && cp -R config/sandbox/. ~/git/pi-sandbox/
# Docker Desktop: Settings → Resources → memory 4 GB, CPUs 6 or more
#   (memory: or set "MemoryMiB": 4096 in ~/Library/Group Containers/group.com.docker/settings-store.json
#    while Docker Desktop is quit)
cd ~/git/pi-sandbox
cp -R profiles/dotnet profiles/myapi      # a profile per repository (section 4a)
git clone <url> repos/myapi               # a separate clone, without local secrets
./check.sh myapi                          # lists what's missing, each with the command that fixes it
./run.sh myapi                            # builds the image on first run (a few GB, several minutes)
```

`check.sh` checks the Mac (Apple Silicon, 24 GB, disk space), Docker (running, memory,
CPUs), the model server (`~/bonsai/bonsai.sh`, llama-server runs, model file complete;
`--sha` checks its SHA-256, ~15 s), the sandbox files, then the profile's own checks (the
clone; .NET: SDK and target framework versions, package feeds; TypeScript: lockfile, test
runner, Node version, registries). FAIL means `run.sh` can't work; warn means something
narrower won't. `run.sh` runs it quietly first and stops on a FAIL.

Pitfalls this setup works around:
- **Tools that download from GitHub** (Gradle's own distribution, some npm install
  scripts) fail: the proxy blocks GitHub on purpose, since it would let pi fetch any
  code. Copy such downloads in from the Mac instead, as plain files.
- **Not every tool honours `HTTPS_PROXY`:** JVM tools read their own proxy settings,
  corepack needs `NODE_USE_ENV_PROXY=1`, yarn reads `YARN_HTTPS_PROXY`.
- **Builds write into the repository**, so a read-only clone can't run tests: hence the
  throwaway copy.
- **x86-64-only tools** (some Android build tools, for one) need Docker Desktop's Rosetta
  for x86_64/amd64 emulation and the image's amd64 C libraries; the two templates don't.
- If you ever put Ollama behind such a proxy: Ollama refuses unknown hostnames (403);
  names ending in `.internal` pass.

Check the isolation any time (after one `./run.sh`, so an image and the network exist):
```sh
IMG=$(docker image ls --format '{{.Repository}}' | grep -m1 '^pi-sandbox-')
docker run --rm --network pi-internal --entrypoint python3 "$IMG" -c "
import socket, urllib.request, urllib.error
try: socket.create_connection(('host.docker.internal', 5037), 2); print('adb REACHABLE')
except OSError: print('adb blocked')
web = urllib.request.build_opener(urllib.request.ProxyHandler({'https': 'http://proxy.internal:8888'}))
for u in ['https://pypi.org/simple/', 'https://registry.npmjs.org/', 'https://api.nuget.org/v3/index.json', 'https://github.com']:
    try: web.open(u, timeout=10); print('allowed', u)
    except urllib.error.HTTPError: print('allowed', u)
    except Exception: print('refused', u)"
```
It should print `adb blocked`, `allowed` only for the last-run profile's package servers,
and `refused https://github.com`.

Remove everything (first copy `out/`, your profiles and anything else you want to keep out
of `~/git/pi-sandbox`; SETUP-MACOS.md, "Removing it", has the steps in full):
```sh
docker rm -f pi-sandbox pi-llama-proxy pi-egress-proxy; docker network rm pi-internal
docker image ls --format '{{.Repository}}' | grep '^pi-sandbox-' | xargs docker rmi
docker rmi pi-egress-proxy alpine/socat
~/bonsai/bonsai.sh stop; rm -rf ~/bonsai       # the model server and model
rm -rf ~/git/pi-sandbox                        # clones, caches, reports, logs and notes too
```
Older images left untagged by rebuilds, and the build cache, can't be told apart from other
projects': `docker image prune -f` and `docker builder prune -af` clear all projects' of them.
If pi also ran directly on the Mac (section 5) and you use it for nothing else:
`npm uninstall -g @earendil-works/pi-coding-agent` (if npm installed it), then `rm -rf ~/.pi`.
If you do use it for other things, only take the `bonsai` provider out of its config.

### 4a. Profiles

Everything project-specific lives in `profiles/<name>/`: `profile.sh` (which clone, image
name, cache folder, the values filled into pi's rules, and how to build the image, prepare
a run and check the setup), `Dockerfile`, `allow.txt`, optionally `map.py` (its own repo
map), a hand-written `OVERVIEW.md` and `PROJECT_NOTES.md`. Shared: the model server, the
proxies, pi's config, `rules/review.md` (the rules, with `{{...}}` from the profile),
`codenav/` and `check.sh`. `./run.sh <profile>` (or `PI_PROFILE`); one profile runs at a time.

For a new repository, `./new-project.sh` asks for the repository, clones it, picks the
template, makes the profile, takes the overview and runs the check. By hand: copy the closest
template (`cp -R profiles/dotnet profiles/<name>`, or `profiles/ts`), set `REPO` and `IMAGE`
in its `profile.sh`, clone the repository there, write `OVERVIEW.md` (10-30 lines: what the
system does, its layers) and run `./check.sh <name>`. Notes are per project, so one profile per repository.
`PI_REPO=<path>` points a run at another clone; `PI_SHELL=1` gives a shell in the sandbox
instead of pi.

**Only the two templates are ever committed.** Your profiles are named after your
repositories, and a profile's `OVERVIEW.md`, `PROJECT_NOTES.md` and `repo-map.md` describe
the project (for a work repository: its system and what pi found in it). So they stay on
the Mac that uses them: gitignored, here and in the sandbox, and `sync-config.sh` copies
only the templates.

The `dotnet` template, for a .NET backend:
- Image: .NET SDK 10.0 (base image) plus 11.0 and 8.0 (`DOTNET_CHANNELS` in
  `profile.sh`; 8 and 9 left support on 2026-11-10 but many backends still target 8), each
  with its runtime, so tests targeting those versions run. `check.sh` reads `global.json`
  and the target frameworks and says which version to add if one is missing, and warns
  about package feeds other than nuget.org (private feeds aren't set up).
- **Review mode works on a throwaway copy.** `dotnet build` and `dotnet test` write `bin/`
  and `obj/` into the repository, so with a read-only clone no test could run. The clone
  is mounted read-only at `/src` and copied into the container (`entry.sh`); pi builds,
  tests and adds its failing test there, and its rules ask it to save every test file it
  adds to `/out/tests/`. Nothing reaches the clone on the Mac.
- NuGet through the proxy (`NUGET_CERT_REVOCATION_MODE=offline`: the CAs' revocation
  servers aren't allowed), packages cached in `cache/dotnet-nuget/`; no telemetry.
- codenav knows C#: `outline`, `show`, `callers`, and a map with the projects (kind,
  target framework, references), files per folder and the HTTP endpoints (controller
  attributes with `[controller]`/`[action]`, minimal APIs with `MapGroup` prefixes).
  Over ~4k tokens it falls back to file counts per folder.
- Tested 2026-12-01 on a generated solution (Web API with controllers + xUnit, .NET 11):
  restore through the proxy, build, 2 tests passing, GitHub refused, map and tools right.
  Not yet tried on a real backend or with Bonsai doing a review.

The `ts` template, for a TypeScript/JavaScript frontend, unit and component tests only
(Vitest/Jest with jsdom or happy-dom; no browser in the image, so no Playwright, Cypress
or Karma):
- Image: `node:24-slim` (pi needs Node 22.19+; `NODE_MAJOR` in `profile.sh`) with npm,
  and pnpm and yarn through corepack, at the version `packageManager` asks for. Allowed:
  registry.npmjs.org, registry.yarnpkg.com, repo.yarnpkg.com.
- **Dependencies are installed before pi starts** (the profile's `SETUP_CMD`, run by
  `entry.sh`; log `out/<profile>/setup.log`): `npm ci`, `pnpm install --frozen-lockfile` or
  `yarn install --immutable/--frozen-lockfile`, by lockfile. A failed setup doesn't stop pi.
- Things that needed care: corepack ignores `HTTPS_PROXY` (fixed with
  `NODE_USE_ENV_PROXY=1`, which Node 24's fetch honours); pnpm 12 fails an install when it
  skips a dependency's build script (`--config.strict-dep-builds=false`; the repository's
  own allow-list still decides which scripts run); a `node_modules` from the Mac has macOS
  binaries, so the review copy leaves it out, and write mode hides the clone's behind a
  throwaway volume (`MASK_DIRS`) owned by pi.
- `CI=true` so Vitest and Jest run once instead of watching.
- codenav reads TypeScript/JavaScript (template literals, regex literals and JSX handled):
  functions, classes and methods, interfaces, types, enums, module-level constants,
  handlers inside components, `describe`/`it`/`test` blocks. The map lists packages, the
  lockfile's package manager, frameworks and test libraries, test scripts, files per folder
  with tests apart, and routes (Next.js `app/` and `pages/`, React Router and similar).
- `check.sh` names the lockfile and test runner, and flags Bun, Karma, E2E-only test
  setups, a Node version other than the image's, and registries other than npm's.
- Tested 2026-12-01 on a React + Vitest + Testing Library project, with npm and with pnpm:
  install through the proxy, 4 tests passing, GitHub refused, write mode leaving the Mac's
  `node_modules` alone. Not yet tried on a real frontend or with Bonsai doing a review.

---

## 5. pi's configuration

pi is installed inside the image (`@earendil-works/pi-coding-agent@1.6.0`). Its config
for the sandbox is `config/sandbox/pi-agent/` (mounted as `~/.pi/agent`):

- `models.json`: provider `bonsai`, `api: openai-completions`, base URL
  `http://llama.internal:8080/v1`, `contextWindow: 131072`, `maxTokens: 16384`, and
  `thinkingLevelMap`: `medium → medium`, `high/xhigh → xhigh`, others unsupported.
  `compat`: `thinkingFormat: openai`, `maxTokensField: max_tokens`,
  `supportsDeveloperRole: false`.
- `settings.json`: default provider/model, compaction keeps 16384 tokens free.
- `extensions/search.ts`, `extensions/codenav.ts`, `extensions/project.ts`: extra tools;
  `extensions/read-guard.ts`, `extensions/squeeze.ts`: hooks on pi's own tools (section 6).

`run.sh` also starts pi with `--tools +grep,+find,+ls` and a set of rules
(`rules/review.md`, project details from the profile):
keep working until done; reports to `/out/`; **a bug counts only with a test that fails
on the current code, with the real command and output in the report**; never invent
output; never change production code; **review the code as it is now: most areas
have no bug, "no bug found" is a normal result; for a proven bug say how it's reached,
how likely it is and what it costs** (an earlier rule that said "nothing was planted"
still made Bonsai hunt for a planted bug: negated words prime a 2-bit model).

`run.sh` also gives pi the profile's `PROJECT_NOTES.md` (not mounted, so pi can't change it):
what earlier runs checked and ruled out, with reasons, plus areas not yet covered. You
curate it from checked results; pi suggests entries in a "Notes for next time" section
of its report. Without it, every session starts from zero and re-examines the same
false leads.

For pi directly on the Mac (outside the sandbox), `config/host-pi/` has the same model
config pointing at `http://127.0.0.1:8080/v1`.

### 5a. SoulForge instead of pi

`PI_AGENT=soulforge ./run.sh <profile>` runs [SoulForge](https://github.com/proxysoul/soulforge)
(proxySoul's coding agent, `@proxysoul/soulforge@2.20.25` from npm; Business Source License
1.1, free for your own use; since renamed Empryo, whose v3 is closed and not used here)
instead of pi: same sandbox, model, rules, project notes and repo map. pi stays the default.

- **In the images:** Bun 1.3.14 (SoulForge runs on Bun), SoulForge, and the language server its
  code intelligence uses, found on PATH: csharp-ls 0.28.0 (0.29 needs .NET 11) or
  typescript-language-server. All installed while building: SoulForge's own installers
  (language servers through Mason, Neovim) download from GitHub, which the proxy refuses.
  Neovim isn't installed: it's an optional addon, for the TUI's editor panel only.
- **Config** (`config/sandbox/soulforge/config.json`, copied fresh into the container each
  run, since SoulForge rewrites it): Bonsai as a custom OpenAI-compatible provider, 128k
  context, medium reasoning. Changed from SoulForge's defaults:
  - `temperature: 1.0` and `max_tokens: 16384` (`reasoning.extraParams`): SoulForge sends
    temperature 0 and 64000, and greedy decoding loops a 2-bit thinking model.
  - No parallel helper agents (`dispatch` off), no desloppify or verify passes, no LLM
    summaries: the model server has one slot, so each would evict the other's cache.
    (`maxConcurrentAgents` stays at 2, SoulForge's minimum; with `dispatch` off it starts none.)
  - All tools sent from the start (`request_tools` off): loading tools on demand changes the
    tool list mid-session, which would make Bonsai read the whole conversation again.
  - Off, for a review: `memory` (it lives in the throwaway copy; `PROJECT_NOTES.md` does this),
    `plan`, `git` (`.git` is read-only; `shell` runs `git log`), the rename/move refactors,
    web search and page fetch. Telemetry off (it would be refused anyway).
- **Its index** (`.soulforge/` in the project, a SQLite database) must be writable, or it
  stops at start. So in review mode it always works on the throwaway copy, even for a profile
  that gives pi the clone read-only (`REVIEW_COPY=0`), and a `.soulforge/` in the clone isn't
  copied. In write mode `.soulforge/` is a throwaway volume (the images make that folder pi's):
  only an empty `.soulforge/` folder stays in the clone. SoulForge adds `.soulforge` to a
  repository's `.gitignore` unless git ignores it already, so the images' git does
  (`core.excludesFile`): the clone's `.gitignore` stays as it is.
- **Rules:** `run.sh` passes the same rules as pi's (with SoulForge's tool names in the
  navigation line, and its `project(action, cwd)` instead of pi's `project(action, path, filter)`), which `entry.sh` writes to `~/.soulforge/SOULFORGE.md`, its global
  instruction file.
- **Sessions** are kept per profile in `soulforge/sessions/<profile>/` (with `PI_REPO`:
  `<profile>-<clone folder>/`), mounted at the
  project's `.soulforge/sessions`, where SoulForge keeps them (the rest of `.soulforge/` is
  thrown away with the copy or volume). Ctrl+P in the TUI, or `--session <id>`, continues one.
- **Thinking level:** `medium`, set in the config: `"effort"` in the bonsai provider's
  `reasoning` block (next to `extraParams`); `xhigh` there for a hard area. pi's `--thinking` has no SoulForge equivalent here.
- **TUI or headless:** the TUI takes no task as an argument: type it there. `--headless "<task>"`
  runs one task, but SoulForge's headless mode ignores the configured tool list and offers
  only its 8 core tools (read, edit_file, multi_edit, grep, glob, shell, project, memory; no
  `soul_*`, `navigate` or `analyze`).

Tested 2026-12-03 on a small TypeScript project with a planted bug (`subtotal` ignoring
`qty`; its tests passed), headless, through `run.sh`: install through the proxy, `project`
ran Vitest, a report in `/out/`, 4 steps in 9.4 minutes. Bonsai spotted the bug and, with no
failing test, listed it as unproven, as the rules ask. The first request was 13,500 tokens,
read in 5 minutes (44 tokens/s); every later step reused the server's cache. The TUI sends
22 tools instead of 8 (~5k tokens more; measured against a fake server). Not yet tried: the TUI
with Bonsai, a real repository, and whether `navigate` gets answers from csharp-ls or
typescript-language-server in the container.

---

## 6. Making it read less (the speed-ups)

1. **Repo map at the start.** `run.sh` generates a ~4k-token map from the clone at every
   start (`codenav.py map`, or the profile's `map.py`): a hand-written overview (the
   profile's `OVERVIEW.md`), the projects or packages, files per folder, endpoints or
   routes, the tests. pi gets it with its rules instead of spending its first 5–10
   minutes on `ls -R` and READMEs.
2. **Tools that read one function.** `outline(file)` (functions with line ranges),
   `show(name)` (one function or `Class.method`), `callers(name)` (uses, with the
   enclosing function). Python is parsed with `ast`; Kotlin, C# and TypeScript/JavaScript
   with small brace-matching scanners that skip strings and comments (a 258-file Kotlin
   codebase parsed cleanly). `outline` of a 351-line file is ~150 tokens instead of ~4,500.
3. **Project notes** (section 5): no run redoes what an earlier one ruled out.
4. **One area per run, medium thinking.** `xhigh` thinking produced 9–11-minute
   thinking stretches; a whole-repo task spent two hours just reading one service.
5. **No second read of the same thing** (`read-guard.ts`). A `read` of a file and range
   already read in this session, with the file unchanged (size, mtime, ctime), is blocked
   with a note that the content is in the context above; asking again right after goes
   through, and compaction starts the record over.
6. **Shorter command output** (`squeeze.ts`). Long `bash` output (40+ lines) loses restore
   chatter, warnings dotnet prints twice, warnings past the first 25 (counted by code),
   stack frames in the runtime, framework or packages, runs of passing-test lines, repeated
   lines, colour codes and progress redraws; errors, failing tests and their messages, the
   project's own frames and the summary stay. When pi cut the output to its last 2000 lines,
   the whole output is squeezed instead, so an error at the start isn't lost. The raw output
   is saved (`/tmp/pi-out/` in the container) and the note at the end names the file.
   Tested with made-up logs: a failing dotnet test run went from 140 lines to 42.
7. **One tool for tests, builds and type checks** (`project.ts`).
   `project(action: "test" | "build" | "typecheck", path, filter)` finds the toolchain
   (.NET: the project a file belongs to, or the .sln/.slnx, and asks which one when there
   are several, and a test file runs the class named after it; npm/pnpm/yarn from the
   lockfile with Vitest or Jest; pytest), runs the
   command with `CI=true`, returns the squeezed output with the exact command and exit code
   on top (the rules ask for both in a report), and stops the whole process group on a
   timeout (30 min by default) or Esc. `npx` never downloads a missing tool. No more turns
   spent guessing the test command.

5–7 come from SoulForge (ProxySoul's coding harness, which can also run here instead of pi:
section 5a), which does the same against cloud API costs. Tested 2026-12-02 with pi 1.6.0 on the Mac against a scripted fake model server, then
in a real run with Bonsai in the container (a Python repo): `project` ran pytest right on the
first call (196 tests). That run read nothing twice and every output was under 40 lines, so
5 and 6 have not yet fired on a real run; real dotnet and pnpm are untried.

A real knowledge graph was considered and skipped: the questions the agent asks
("where is X", "show me X", "who calls X") are answered directly by the tools in 2.
Skipped for now: unattended overnight runs, one area each.

---

## 7. Using it

```sh
cd ~/git/pi-sandbox
git -C repos/myapi -c core.hooksPath=/dev/null checkout . && git -C repos/myapi clean -fd   # clean clone
./run.sh myapi --thinking medium "Scope: only <file or feature>. The tests pass.
Use outline/show. If you find a bug, prove it with a failing test, run it,
and write /out/FINDINGS.md. If there is none, say what you checked. Then the next area."
```
- `/quit` ends pi (Esc only interrupts). One pi at a time.
- With SoulForge (section 5a): `PI_AGENT=soulforge ./run.sh myapi`, then type the same task
  in its window (`/quit` ends it, Ctrl+X interrupts). Reports land in the same place.
- Afterwards: `cat out/myapi/FINDINGS.md` (and `out/myapi/tests/`), then **check every
  finding**: rerun its failing test yourself and read the code. A failing test proves the
  code doesn't do what the agent expected, not that the agent expected the right thing.
- `~/bonsai/bonsai.sh stop` when done. Everything else to do after a run (reports, notes,
  resetting the clone after write mode, what to clear now and then): SETUP-MACOS.md step 10b.

**What the first real runs showed:** gpt-oss produced one real finding among many false
ones. Bonsai ran the tests first, dropped false leads by itself, called a well-tested
service clean, and in a later run found and proved a small real bug, though it overstated
its severity: hence the rule to say how a bug is reached, how likely it is and what it costs.

---

## 8. Keeping this folder current

The live files stay in `~/git/pi-sandbox`, `~/bonsai` and `~/.pi/agent`. After changing
any of them:
```sh
scripts/sync-config.sh && git diff
```
It copies only configs, scripts and the template profiles (and SoulForge's
`soulforge/config.json`): no clone, caches, logs, sessions, model, credentials, your own
profiles, or any `OVERVIEW.md` / `PROJECT_NOTES.md`.
