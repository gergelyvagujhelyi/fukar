# Profile "ts": a TypeScript/JavaScript frontend, bug hunting (review) with unit and component
# tests (Vitest/Jest, jsdom/happy-dom; no browser, so no Playwright/Cypress E2E).
# Sourced by run.sh and check.sh from the sandbox folder; REPO_DIR is the clone (absolute).
# For a second frontend, copy this folder (cp -R profiles/ts profiles/<name>), set REPO and
# IMAGE below, and write its OVERVIEW.md and PROJECT_NOTES.md: notes are per project.

REPO=repos/ts                       # the clone pi works on, relative to the sandbox (PI_REPO overrides)
REPO_URL=                           # optional: what check.sh suggests cloning when it's missing
IMAGE=pi-sandbox-ts
CACHE_DIR=cache/ts                  # npm/pnpm/yarn caches and corepack's downloads, mounted at CACHE_TARGET
CACHE_TARGET=/home/pi/.cache
REVIEW_COPY=1                       # review mode: pi works on a throwaway copy (installs write node_modules/)
MASK_DIRS=node_modules              # write mode: the clone's node_modules stays the Mac's (a throwaway volume)
MAP_FLAVOR=frontend
NODE_MAJOR=24                       # Node in the image (pi needs 22.19 or newer)

# Installs the dependencies before pi starts, with the package manager the lockfile names
# (pnpm and yarn through corepack, at the version package.json's packageManager asks for).
SETUP_LABEL="installing dependencies"
SETUP_CMD='if [ ! -f package.json ]; then echo "no package.json at the root: nothing to install"
elif [ -f pnpm-lock.yaml ]; then pnpm install --frozen-lockfile --config.strict-dep-builds=false
elif [ -f yarn.lock ] && [ -f .yarnrc.yml ]; then yarn install --immutable
elif [ -f yarn.lock ]; then yarn install --frozen-lockfile
elif [ -f package-lock.json ] || [ -f npm-shrinkwrap.json ]; then npm ci
else npm install; fi'

# Filled into rules/review.md:
WORK_NOTE='/work is a throwaway copy of the repository in review mode, deleted when the run ends'
PROD_CODE='production code (anything that is not a test file, test helper or test setup)'
MAP_DESC='the packages and their test scripts, the source files and the routes'
TOOLS='Tools: the dependencies are installed already (log: /out/setup.log). project(action: "test" | "typecheck" | "build", path, filter) runs tests, the type check or the build with the right command and shortens the output; by hand, tests: the package.json test script with the package manager the lockfile names, e.g. "npm test -- <file>" or "pnpm test <file>", or the runner directly: "npx vitest run <file>" / "npx jest <file>"; add "--maxWorkers=2" if a run runs out of memory (the sandbox has 3 GB). Type check "npx tsc --noEmit" (with -p <tsconfig> if there are several). There is no browser: tests run in jsdom or happy-dom, and Playwright or Cypress tests cannot run here. Put your failing test where the repository keeps its tests (next to the code as *.test.ts(x), or in __tests__/), and save a copy of every test file you add or change under /out/tests/ (same relative path): in review mode /work is deleted when the run ends. Lint and type errors are leads to check, not bugs by themselves.'

profile_build() {
  docker build -q -t "$IMAGE" --build-arg NODE_MAJOR="$NODE_MAJOR" "profiles/$PROFILE" >/dev/null
}

profile_prepare() {
  mkdir -p "$CACHE_DIR"
}

# Uses check.sh's ok/info/warn/fail and DOCKER_UP.
profile_check() {
  if [ ! -d "$REPO_DIR" ]; then
    if [ -n "$REPO_URL" ]; then FIX="fix: git clone $REPO_URL \"$REPO_DIR\""
    else FIX="fix: git clone <your repository's URL> \"$REPO_DIR\"   (a separate clone, without local secrets)"; fi
    fail "The clone pi works on is missing ($REPO_DIR)" "$FIX" \
         "     or point at another clone: PI_REPO=/path/to/clone ./run.sh $PROFILE"
    return
  fi
  if [ -d "$REPO_DIR/.git" ]; then
    ok "Clone $REPO_DIR ($(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null) at $(git -C "$REPO_DIR" log -1 --format='%h, %cs' 2>/dev/null))"
  else
    warn "$REPO_DIR is not a git clone: write mode can't protect .git, and you can't see pi's changes with git diff"
  fi
  if [ ! -f "$REPO_DIR/package.json" ]; then
    fail "No package.json at the root of $REPO_DIR: is it a JavaScript/TypeScript repository?"
    return
  fi
  R=$REPO_DIR
  if [ -f "$R/pnpm-lock.yaml" ]; then ok "Lockfile: pnpm"
  elif [ -f "$R/yarn.lock" ]; then ok "Lockfile: yarn$( [ -f "$R/.yarnrc.yml" ] && echo ' (Berry)' || echo ' (classic)')"
  elif [ -f "$R/package-lock.json" ] || [ -f "$R/npm-shrinkwrap.json" ]; then ok "Lockfile: npm"
  elif [ -f "$R/bun.lockb" ] || [ -f "$R/bun.lock" ]; then
    fail "The repository uses Bun (bun.lock), which isn't in the image" \
         "Bun as package manager and test runner isn't set up in this profile."
  else
    warn "No lockfile: the setup runs npm install, which resolves today's versions, not the repository's"
  fi
  # Every package.json (monorepos too), without node_modules
  PKGS=$(find "$R" \( -name node_modules -o -name .git -o -name dist \) -prune -o -name package.json -print 2>/dev/null)
  ALL=$(printf '%s\n' "$PKGS" | while read -r p; do cat "$p"; done)
  has() { printf '%s' "$ALL" | grep -q "\"$1\"[[:space:]]*:"; }
  RUNNERS=
  for t in vitest jest karma mocha ava; do has "$t" && RUNNERS="$RUNNERS $t"; done
  if [ -n "$RUNNERS" ]; then
    ok "Test runner:$RUNNERS$(has jsdom && echo ', jsdom')$(has happy-dom && echo ', happy-dom')"
  else
    warn "No test runner (Vitest, Jest, Karma, Mocha, AVA) in any package.json: pi has nothing to run tests with"
  fi
  if has karma; then
    warn "Karma runs tests in a real browser, which the image doesn't have: those tests can't run here"
  fi
  E2E=
  has @playwright/test && E2E="$E2E Playwright"
  has cypress && E2E="$E2E Cypress"
  [ -n "$E2E" ] && info "E2E tests ($E2E) can't run here (no browser); unit and component tests can"
  # Node version the repository asks for: .nvmrc, .node-version, engines.node
  WANT=$(cat "$R/.nvmrc" "$R/.node-version" 2>/dev/null | sed -En 's/^[^0-9]*([0-9]+).*/\1/p' | head -1)
  [ -z "$WANT" ] && WANT=$(sed -En 's/.*"node"[[:space:]]*:[[:space:]]*"[^0-9]*([0-9]+)[^"]*".*/\1/p' "$R/package.json" | head -1)
  if [ -n "$WANT" ] && [ "$WANT" != "$NODE_MAJOR" ]; then
    if [ "$WANT" -lt 22 ]; then
      warn "The repository asks for Node $WANT; the image has $NODE_MAJOR (pi needs 22.19 or newer, so it can't go lower)" \
           "Tests usually still run; if they don't, that's why."
    else
      warn "The repository asks for Node $WANT; the image has $NODE_MAJOR" \
           "fix if tests misbehave: NODE_MAJOR=$WANT in profiles/$PROFILE/profile.sh (run.sh rebuilds the image)"
    fi
  elif [ -n "$WANT" ]; then
    ok "Node $WANT, as the repository asks"
  fi
  # Registries other than npm's (.npmrc, .yarnrc.yml): the proxy refuses them.
  REGS=$(find "$R" \( -name node_modules -o -name .git \) -prune -o \( -name .npmrc -o -name .yarnrc.yml -o -name .yarnrc \) -print 2>/dev/null \
         | while read -r f; do grep -hoiE 'https?://[^/"'"'"' ]+' "$f"; done | sed -E 's#https?://##' \
         | grep -viE '^(registry\.npmjs\.org|registry\.yarnpkg\.com|repo\.yarnpkg\.com)$' | sort -u | tr '\n' ' ')
  if [ -n "$REGS" ]; then
    warn "The repository names other package registries: $REGS" \
         "The proxy allows npm's and yarn's registries only, so installing from them fails. A public one: add" \
         "its host to profiles/$PROFILE/allow.txt. A private one also needs a token inside the sandbox (not set up)."
  fi
  [ -f "profiles/$PROFILE/OVERVIEW.md" ] || info "No profiles/$PROFILE/OVERVIEW.md: pi gets the generated map only; 10-30 lines on what the app does and how it's built save it exploring"
}
