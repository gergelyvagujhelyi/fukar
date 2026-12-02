# pi sandbox

pi runs in Docker and sees only one clone of a repository (a separate clone, without local
secrets). What it works on, and with which tools, comes from a **profile** in `profiles/`,
one per repository. Two templates come with it:

| Template | For | Image | Review mode |
|---|---|---|---|
| `dotnet` | a .NET (C#) backend | .NET SDKs 10.0 (base), 11.0 and 8.0 | a throwaway copy of the clone (builds write `bin/`, `obj/`) |
| `ts` | a TypeScript/JavaScript frontend | Node 24, npm, pnpm and yarn (corepack); unit/component tests only (Vitest/Jest, jsdom), no browser | a throwaway copy; dependencies installed before pi starts |

Model: Ternary Bonsai 2.5 27B (PrismML), 128k context (131072), served on the Mac by
PrismML's llama.cpp at 127.0.0.1:8080: `~/bonsai/bonsai.sh start|stop|status|log`.
`run.sh` starts it if needed; it holds ~11.3 GB until stopped. One profile runs at a time.

Network (internal Docker network `pi-internal`, no direct way out):
- `pi-llama-proxy` (socat): the model server only, as `llama.internal:8080`.
- `pi-egress-proxy` (tinyproxy, `egress/`): HTTP(S) to the profile's package servers only
  (`profiles/<name>/allow.txt`: dotnet nuget.org; ts the npm and yarn registries), as
  `proxy.internal:8888`. Everything else is refused: GitHub, the project's own servers, the
  Mac, the LAN. `run.sh` rebuilds and restarts the proxy when the list (or the profile) changes.

**A new project:** copy the closest template and name it after the repository:

    cp -R profiles/dotnet profiles/myapi          # or profiles/ts for a frontend
    # in profiles/myapi/profile.sh: REPO=repos/myapi, IMAGE=pi-sandbox-myapi
    git clone <url> repos/myapi                   # a separate clone, without local secrets
    # optional: profiles/myapi/OVERVIEW.md, 10-30 lines on what the system does and its layers
    ./check.sh myapi                              # what's missing, each with the command that fixes it

Then:

    ./run.sh myapi                # review mode: reports to out/myapi/ (/out inside)
    export PI_PROFILE=myapi       # then ./run.sh and ./check.sh need no profile name
    PI_WRITE=1 ./run.sh myapi     # write mode: pi may edit/add files in the clone; .git read-only
    PI_REPO=~/src/other ./run.sh myapi   # another clone than the profile's
    PI_SHELL=1 ./run.sh myapi     # a shell in the sandbox instead of pi (no model needed)
    ./run.sh myapi -c             # continue the last session
    ./run.sh myapi --thinking medium     # Bonsai knows medium and xhigh (high = xhigh)

    git -C repos/myapi status     # what pi changed (write mode)
    git -C repos/myapi -c core.hooksPath=/dev/null checkout . && git -C repos/myapi clean -fd   # reset
    git -C repos/myapi -c core.hooksPath=/dev/null pull                                          # update

What's where:
- `run.sh`, `check.sh`, `entry.sh` (the containers' entry: the throwaway copy, the profile's
  setup such as installing dependencies, then pi)
- `rules/review.md`: pi's rules, with `{{...}}` filled from the profile
- `profiles/<name>/`: `profile.sh` (clone, image, cache, rule values, build/prepare/check
  steps), `Dockerfile`, `allow.txt`, optionally `map.py` (the profile's own repo map instead
  of codenav's), `OVERVIEW.md` (hand-written, optional), `PROJECT_NOTES.md` (what earlier
  runs ruled out; curated by hand, pi can't change it; `run.sh` starts an empty one),
  `repo-map.md` (generated at each start)
- `pi-agent/`: pi's config, extensions and session logs (shared by all profiles)
- `codenav/`: the code navigation tools
- `repos/` clones, `cache/` package caches, `out/` reports

**What never gets committed** (`.gitignore`): every profile except the two templates (your
profiles are named after your repositories), and in any folder `OVERVIEW.md`,
`PROJECT_NOTES.md` and `repo-map.md`: they describe the project and what pi found in it,
so they stay on the Mac that uses them. Also the clones, caches, reports, pi's session logs
and credentials.

Code navigation (`codenav/`): at every start `run.sh` makes a repo map (~4k tokens; a .NET
repository's projects, files and HTTP endpoints, or a frontend's packages, test scripts,
files and routes) and gives it to pi; pi also has the tools `outline(file)`, `show(name)`
and `callers(name)` for Python, Kotlin, C# and TypeScript/JavaScript
(`pi-agent/extensions/codenav.ts`), so it reads single functions instead of whole files.

Reading less, three more extensions (`pi-agent/extensions/`): `read-guard.ts` blocks a second
`read` of an unchanged file (same lines) and says the content is already in the context;
`squeeze.ts` shortens long `bash` output (restore chatter, repeated warnings, library stack
frames, passing-test lines) and saves the raw output under `/tmp/pi-out/`; `project.ts` is a
tool, `project(action: "test" | "build" | "typecheck", path, filter)`, that picks the command
(.NET, npm/pnpm/yarn with Vitest/Jest, pytest), runs it and returns the shortened output with
the exact command and exit code on top.

Inside the container, dotnet: `dotnet build`, `dotnet test` (both modes; in review mode on
the copy, so pi's tests are lost at the end unless saved to `/out/tests/`, which its rules
ask for). NuGet packages are cached in `cache/dotnet-nuget/`. A repository that pins another
SDK in `global.json` or targets another .NET: `check.sh` says so; add the version to
`DOTNET_CHANNELS` in the profile. Private NuGet feeds aren't set up.

Inside the container, ts: the dependencies are installed before pi starts (`npm ci`,
`pnpm install --frozen-lockfile` or `yarn install`, by lockfile; log `out/<profile>/setup.log`),
then `npm test` / `pnpm test` / `npx vitest run <file>` / `npx tsc --noEmit`. No browser:
Playwright, Cypress and Karma tests can't run. Caches in `cache/ts/`. In write mode the
clone's `node_modules` is hidden behind a throwaway volume (`MASK_DIRS`), so the Mac's
stays as it is. `check.sh` names a Node version, Bun or a registry the setup can't serve.

pi's logs: `pi-agent/sessions/--work--/*.jsonl`
Proxy log (what was allowed/refused): `docker logs pi-egress-proxy`
Remove the proxies: `docker rm -f pi-llama-proxy pi-egress-proxy && docker network rm pi-internal`
Setup step by step: SETUP-MACOS.md in the fukar repository (https://github.com/gergelyvagujhelyi/fukar); background: its README.md
