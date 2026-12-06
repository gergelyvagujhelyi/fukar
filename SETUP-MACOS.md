# Setting it up on a Mac, step by step

From a Mac with nothing installed to pi reviewing one of your repositories. About an hour,
most of it downloads (the model is 7.3 GB, an image a few GB). SoulForge, the other agent the
sandbox can run instead of pi, comes with the same setup: step 10a. Every command is meant to be
pasted into Terminal as it is; lines starting with `#` are comments.

If something fails, `./check.sh <profile>` (step 8) says what's missing and how to fix it.
Steps 6–9 (a profile for your repository) can also run as one script that asks as it goes:
`./new-project.sh`, after step 5.

---

## 0. Before you start

- **The Mac:** Apple Silicon (M1 or newer) with **24 GB** of memory, and ~20 GB of free disk.
  Check:  > About This Mac shows "Chip Apple M…" and "Memory 24 GB". With less memory
  the model and Docker don't fit together.
- **At work:**
  - Ask whether you may run an AI coding agent on company code. What to tell them: the
    model runs on the Mac itself, so no code leaves it; the agent runs in a container that
    reaches only package registries (nuget.org, npm) and sees only one clone of one repository.
  - Docker Desktop is free for personal use and small companies; larger companies need a
    paid Docker subscription (IT may have one already).
  - A company proxy or TLS inspection (Zscaler and similar), and private package feeds
    (Azure Artifacts, Artifactory, GitHub Packages), are not supported yet: see
    "Known limits" at the end.

## 1. Command line tools (git)

```sh
xcode-select --install
```
A window asks to install the tools: click Install. If it says they're already installed,
go on. Check: `git --version` prints a version.

## 2. Docker Desktop

1. Download Docker Desktop for Mac with **Apple silicon** from
   https://docs.docker.com/desktop/setup/install/mac-install/ , open the `.dmg`, drag
   Docker to Applications, and start it from Applications. Accept the terms; you can skip
   signing in.
2. Wait until the whale icon in the menu bar says Docker Desktop is running.
3. Docker Desktop → **Settings** (gear icon) → **Resources**:
   - **Memory limit: 4 GB.** Not more: the model needs ~11 GB of the 24, and Docker keeps
     whatever it once used until it restarts.
   - **CPU limit: 6 or more.**
   - Click **Apply & restart**.

Check: `docker info --format '{{.MemTotal}} {{.NCPU}}'` prints roughly `4000000000 6` (or
more CPUs).

## 3. This repository

```sh
mkdir -p ~/git && cd ~/git
git clone https://github.com/gergelyvagujhelyi/fukar.git
cd fukar
```

## 4. The model server

Downloads PrismML's llama.cpp (from GitHub) and the model (from Hugging Face), checks
both, and installs the start script. If your network blocks those sites, run this part on
another network and copy the `~/bonsai` folder over.

```sh
mkdir -p ~/bonsai/models ~/bonsai/logs ~/bonsai/dl
cd ~/bonsai/dl
curl -fLO https://github.com/PrismML-Eng/llama.cpp/releases/download/prism-b12178-03ec600/llama-prism-b12178-03ec600-bin-macos-arm64.tar.gz
shasum -a 256 llama-prism-b12178-03ec600-bin-macos-arm64.tar.gz
# must print: 94d791a4ad9d6ea0c9884929830352397af8274ca107afab497b1de0147bf99b
cd ~/bonsai && tar -xzf dl/llama-prism-b12178-03ec600-bin-macos-arm64.tar.gz && ln -sfn llama-prism-b12178-03ec600 bin

cd ~/bonsai/models
curl -fL -C - -o Ternary-Bonsai-2.5-27B-PQ2_0.gguf \
  https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-PQ2_0.gguf
# (if the download breaks off, run the same curl line again: -C - resumes it)
shasum -a 256 Ternary-Bonsai-2.5-27B-PQ2_0.gguf
# must print: 103a11c94324029d8bae3f8152f30bba414730064cfb77438f8589db72e1aa85

cp ~/git/fukar/config/model-server/bonsai.sh ~/bonsai/ && chmod +x ~/bonsai/bonsai.sh
```

Try it once:
```sh
~/bonsai/bonsai.sh start     # "loading..." then "ready on http://127.0.0.1:8080/v1"
curl -s http://127.0.0.1:8080/health; echo
~/bonsai/bonsai.sh stop      # frees the ~11 GB again; run.sh starts it when needed
```

## 5. The sandbox

```sh
mkdir -p ~/git/pi-sandbox
cp -R ~/git/fukar/config/sandbox/. ~/git/pi-sandbox/
cd ~/git/pi-sandbox
```

From here on, all commands run in `~/git/pi-sandbox`.

## 6. A profile for your repository

**The quick way:** let the script do steps 6–9, asking as it goes:

```sh
./new-project.sh
```

It asks for the repository (its clone URL, or the path of a checkout on this Mac) and a
name. It clones the repository into `repos/<name>`, picks the template from what's in it
(`.csproj` files: dotnet; a `package.json`: ts), makes the profile, lets you type the
overview (step 7), runs `./check.sh` and offers the first start (step 9). It never
overwrites anything: it refuses a name that's already a profile, and reuses an existing
clone only if it's of the same repository. Then go on with step 10.

**By hand:** one profile per repository, named after it. Pick the template: `dotnet` for a .NET (C#)
backend, `ts` for a TypeScript/JavaScript frontend. Set the two names, then paste the rest:

```sh
NAME=billing-api      # your repository's name: lowercase letters, digits and dashes
TEMPLATE=dotnet       # or: ts

cp -R profiles/$TEMPLATE profiles/$NAME
sed -i '' -e "s#^REPO=repos/$TEMPLATE#REPO=repos/$NAME#" \
          -e "s#^IMAGE=pi-sandbox-$TEMPLATE#IMAGE=pi-sandbox-$NAME#" profiles/$NAME/profile.sh
grep -E '^(REPO|IMAGE)=' profiles/$NAME/profile.sh
# prints: REPO=repos/billing-api ...  and  IMAGE=pi-sandbox-billing-api
```

Your profiles, and everything they hold about the repository, never get committed (the
sandbox's `.gitignore`); only the two templates are shared.

## 7. A clone for pi

A **separate** clone, not the one you work in: pi only ever sees this one, and it should hold
no local secrets (`.env` files, keys).

```sh
git clone <your repository's URL> repos/$NAME
```

Optional, but it saves the model minutes of exploring at every start: describe the system
in `profiles/$NAME/OVERVIEW.md`, 10–30 lines, for example:

```sh
cat > profiles/$NAME/OVERVIEW.md <<'EOF'
## What this is
Billing API: issues invoices and takes card payments for the web shop. ASP.NET Core 10,
EF Core on PostgreSQL. Layers: Api (controllers) -> Application (services) -> Domain;
Infrastructure holds the database and the payment provider's client.
Tests: tests/*.Tests (xUnit), unit tests only; integration tests need a database and
can't run in the sandbox.
EOF
```

## 8. Check

```sh
./check.sh $NAME
```

It lists every check with `ok`, `info`, `warn` or `FAIL`; each problem comes with the
command or setting that fixes it. Fix every `FAIL` and run it again until it ends with
**"All set: ./run.sh $NAME"** (or "Ready to run, with N warning(s)": read them, they say
what won't work, for example tests for a .NET version the image lacks).

## 9. First start: build the image and try the tests by hand

The first start builds the sandbox image (a few minutes). `PI_SHELL=1` gives you a shell
inside the sandbox instead of the agent, so you can see that the build and the tests work
before the model spends time on them:

```sh
PI_SHELL=1 ./run.sh $NAME
```

Inside (the prompt changes), run the repository's tests:
```sh
dotnet test          # dotnet profile; the first run downloads packages (minutes)
npm test             # ts profile (or pnpm test / yarn test); dependencies are installed already
exit
```

If they fail here, they'll fail for pi too: the output usually says why (a missing SDK, a
blocked package feed, a test that needs a database).

## 10. Let pi review

Give it one small area per run: the model reads slowly (~50 tokens/s), and a whole-repo
task spends hours just reading.

```sh
./run.sh $NAME --thinking medium "Scope: only <one feature, folder or file>. Look for real bugs.
Prove each one with a failing test and save it under /out/tests/. If there is none, say what you checked."
```

- It works on its own; this can take an hour or more. Leave it running.
- `/quit` ends pi (Esc only interrupts it).
- Its report: `out/$NAME/FINDINGS.md`, its tests: `out/$NAME/tests/`. In review mode it
  works on a throwaway copy: your clone stays as it was.
- **Check every finding yourself**: run its failing test and read the code. A failing test
  proves the code doesn't do what the agent expected, not that it expected the right thing.
- Write what you ruled out into `profiles/$NAME/PROJECT_NOTES.md` (one line each, with the
  reason; the report ends with suggestions). pi reads it at every start and won't redo it.
- When you're done for the day: `~/bonsai/bonsai.sh stop`.

## 10a. Or let SoulForge review

The same review with SoulForge (proxySoul's coding agent) instead of pi: same sandbox, model,
rules, project notes and reports. It's already in the image; nothing more to install.

```sh
PI_AGENT=soulforge ./run.sh $NAME
```

- Its window (a TUI) opens: type the task there, the same kind as in step 10. It takes no
  task on the command line.
- Its first answer takes longer than pi's: it starts with ~18k tokens of instructions and
  tools, about 7 minutes of reading for the model. After that, each step reads only what's
  new, as with pi.
- `/quit` (or Ctrl+C) ends it, Ctrl+X stops an answer.
- **Continue an earlier session:** Ctrl+P in its window lists this profile's sessions; pick
  one. Or start with its id: `PI_AGENT=soulforge ./run.sh $NAME --session <id>`. They're kept
  in `soulforge/sessions/$NAME/`.
- **Thinking harder:** pi's `--thinking` doesn't apply. SoulForge thinks at `medium`, set in
  `soulforge/config.json` (in the provider's `reasoning` block): change `"effort": "medium"`
  to `"effort": "xhigh"` there for a hard area (the model knows only these two), and back
  afterwards. Every SoulForge run reads it; xhigh replies take longer.
- Without the window, one task: `PI_AGENT=soulforge ./run.sh $NAME --headless "<task>"`.
  That mode has only SoulForge's basic tools (read, edit, search, shell, tests), not its
  code-intelligence ones (`soul_*`, `navigate`), so prefer the window. It saves the session
  only with `--save-session` (it prints the id for `--session <id>`).
- Reports go to `out/$NAME/` as with pi, and it reads the same `PROJECT_NOTES.md`.

## 10b. After a run

The agent's container is gone when it ends (and in review mode the throwaway copy with it),
but a few things stay behind. In this order:

1. **Stop the model server**: it keeps ~11 GB until stopped, and checking findings doesn't
   need it.
   ```sh
   ~/bonsai/bonsai.sh stop
   ```
2. **Check each finding** (step 10): read `out/$NAME/FINDINGS.md`, rerun its failing test in
   the sandbox (`PI_SHELL=1 ./run.sh $NAME`, so Docker is still needed here) and read the code.
3. **Keep what you want.** The next run writes a new `FINDINGS.md` over this one and adds to
   `out/$NAME/tests/`, and it sees everything in `out/$NAME/`. So keep a copy outside it,
   after checking with `ls -l out/$NAME` that the report is this run's (a run stopped early
   may have written none, and the one there is then an older run's):
   ```sh
   D=out/archive/$NAME-$(date +%Y-%m-%d-%H%M); mkdir -p "$D"
   cp -R out/$NAME/FINDINGS.md out/$NAME/tests "$D/" 2>/dev/null; ls "$D"
   ```
4. **Note what was ruled out** in `profiles/$NAME/PROJECT_NOTES.md`, one line each with the
   reason; the report's "Notes for next time" suggests entries. The next run reads it.
5. **After write mode only** (`PI_WRITE=1`; review mode never changes the clone): see what
   the agent changed, keep what you want, then put the clone back:
   ```sh
   git -C repos/$NAME status
   git -C repos/$NAME clean -nd       # what the next line would delete: every untracked file
   git -C repos/$NAME -c core.hooksPath=/dev/null checkout . && git -C repos/$NAME clean -fd
   ```
   `clean -fd` deletes all untracked files, including any that were there before the run,
   and keeps ignored ones, such as `bin/` and `obj/` from a build in write mode. With
   SoulForge it also removes the empty `.soulforge/` folder it leaves.
6. **Quit Docker Desktop** (whale icon > Quit) if you need its memory back: its VM keeps what
   it once used, up to 4 GB, until it restarts.

Now and then, not after every run, and only while no run is going (all of it is recreated
when needed):
```sh
du -sh pi-agent/sessions soulforge/sessions cache out 2>/dev/null   # what takes space
rm -rf pi-agent/sessions/*                  # pi's sessions, all profiles (./run.sh -c needs the last)
rm -rf soulforge/sessions/$NAME soulforge/sessions/$NAME-*   # SoulForge's, this profile (and PI_REPO runs)
( . profiles/$NAME/profile.sh && rm -rf "$CACHE_DIR" )      # its packages: the next run downloads them
docker rm -f pi-llama-proxy pi-egress-proxy # the two small proxies; run.sh starts them again
```

## 11. Day to day

```sh
cd ~/git/pi-sandbox
export PI_PROFILE=billing-api            # then ./run.sh and ./check.sh need no name
git -C repos/billing-api -c core.hooksPath=/dev/null pull       # update pi's clone
./run.sh -c                              # continue pi's last session
PI_WRITE=1 ./run.sh                      # write mode: pi may change the clone (not .git);
                                         # see what it did with: git -C repos/billing-api diff
PI_AGENT=soulforge ./run.sh              # SoulForge instead of pi (step 10a); works with PI_WRITE too
PI_AGENT=soulforge ./run.sh --session <id>   # continue a SoulForge session (or Ctrl+P in its window)
```

A second repository: steps 6–8 again with another `NAME`. A newer version of this setup:
`git -C ~/git/fukar pull`, then copy `config/sandbox/.` over `~/git/pi-sandbox/`
again (your profiles, clones, notes and reports aren't in it, so they stay). `run.sh`
rebuilds the image when a Dockerfile changed.

**Your own profiles and a newer setup:** a profile's `Dockerfile` is a copy of the template's
from when you made it, so it doesn't get what was added since. For SoulForge
(`PI_AGENT=soulforge` says "SoulForge isn't in this image" otherwise): copy the two
SoulForge blocks from `profiles/dotnet/Dockerfile` (or `profiles/ts/Dockerfile`) into
`profiles/$NAME/Dockerfile` at the same places: the one with `BUN_VERSION` after the pi
install, the one with `SOULFORGE_VERSION` after `useradd`, and add `/work/.soulforge` to the
`mkdir -p` and `chown pi` of the `useradd` line, and the `/etc/gitexclude` line after it
(write mode needs both). Or start again from the template:
`cp profiles/$TEMPLATE/Dockerfile profiles/$NAME/` (if you hadn't changed yours). A profile
whose language has no language server in the image (Kotlin, Python, ...) still works:
SoulForge parses the code itself, only `navigate` has less to go on; for Python, add
`pyright@1` to the `npm install -g` line with `bun`.

## Known limits

- **Company proxy or TLS inspection:** building the image and the sandbox's package
  downloads fail (certificate errors, timeouts). Not supported yet: it needs the company's
  root certificate in the images and the company proxy as the sandbox proxy's upstream.
- **Private package feeds:** `check.sh` names them. Restores from them fail: the sandbox
  allows only nuget.org (dotnet) and the npm and yarn registries (ts), and has no
  credentials. A public extra feed: add its host to `profiles/$NAME/allow.txt`.
- **Tests that need a database or other services** can't run; unit tests can.
- **Frontends:** no browser, so no Playwright, Cypress or Karma tests; Vitest and Jest
  with jsdom or happy-dom work.
- **SoulForge:** `--headless` runs get only its basic tools; its window gets them all. Its
  editor panel stays empty (Neovim isn't installed: its plugins would come from GitHub).

## Removing it

1. **Keep what you want first.** Step 3 deletes `~/git/pi-sandbox`, and with it:
   - reports, project notes and your profiles (`out/`, `profiles/`): copy them out;
   - pi's and SoulForge's sessions (`pi-agent/sessions`, `soulforge/sessions`): copy them
     too if you want them;
   - files of the setup you changed (rules, pi's settings and extensions, `run.sh`, ...):
     copy them too. If you keep your own fork of this repository, `scripts/sync-config.sh`
     brings them back into it instead (README section 8);
   - after write mode, changes still in the clones. To see them, in every clone:
     `for r in ~/git/pi-sandbox/repos/*/; do echo "$r"; git -C "$r" status --short; done`
   ```sh
   D=~/fukar-backup; mkdir -p "$D"
   cp -R ~/git/pi-sandbox/out ~/git/pi-sandbox/profiles "$D/"; ls "$D"
   # sessions too:  cp -R ~/git/pi-sandbox/pi-agent/sessions ~/git/pi-sandbox/soulforge/sessions "$D/"
   ```
2. **Docker's part**, with Docker Desktop running:
   ```sh
   docker rm -f pi-sandbox pi-llama-proxy pi-egress-proxy; docker network rm pi-internal
   docker image ls --format '{{.Repository}}' | grep '^pi-sandbox-' | xargs docker rmi
   docker rmi pi-egress-proxy alpine/socat
   ```
   That removes the images by name, but each rebuild (after a Dockerfile changed) left the
   one before it behind, untagged, often several GB each. And the builds left a cache.
   Neither can be told apart from other projects', so these two clear all of them; skip
   them if other projects' rebuilds being slower once matters:
   ```sh
   docker image prune -f          # untagged images no container uses, all projects'
   docker builder prune -af       # the build cache, all projects'
   ```
3. **The model server, the model and the sandbox** (clones, caches, reports, logs and notes
   too):
   ```sh
   ~/bonsai/bonsai.sh stop; rm -rf ~/bonsai ~/git/pi-sandbox
   ```
4. **Only if you also ran pi directly on the Mac** (README section 5; this guide doesn't),
   **and use pi for nothing else.** If you do use it for other things, keep pi and `~/.pi`:
   take the `bonsai` provider out of `~/.pi/agent/models.json` and set another
   `defaultProvider` and `defaultModel` in `~/.pi/agent/settings.json`, and stop here.
   If you installed it with npm (`npm ls -g @earendil-works/pi-coding-agent` lists it):
   ```sh
   npm uninstall -g @earendil-works/pi-coding-agent
   ```
   Otherwise remove it the way you installed it (`which pi` shows where it is). Then its
   config, sessions, stored credentials and the rg/fd it downloaded:
   ```sh
   rm -rf ~/.pi
   ```
5. **Only if nothing else needs them:**
   - Docker Desktop: Docker Desktop > Troubleshoot (the bug icon) > Uninstall, then move it
     from Applications to the Bin. This deletes all its containers, images and volumes too,
     so step 2 can be skipped. It leaves `~/.docker` and
     `~/Library/Group Containers/group.com.docker` behind, and sometimes
     `~/Library/Containers/com.docker.docker` (https://docs.docker.com/desktop/uninstall/).
     `rm -rf ~/.docker` for the first; the other two in Finder (Go > Go to Folder): macOS
     refuses Terminal there unless it has Full Disk Access.
   - The command line tools (setup step 1): `sudo rm -rf /Library/Developer/CommandLineTools`.
     git goes with them.
   - This repository: `rm -rf ~/git/fukar`.

Nothing else of fukar's own stays: its files add no login item, launchd job or shell profile
line, and the model server runs only until it's stopped. Docker Desktop does add a login
item; if you keep Docker Desktop but not this, turn it off in Docker Desktop > Settings >
General > "Start Docker Desktop when you sign in".
