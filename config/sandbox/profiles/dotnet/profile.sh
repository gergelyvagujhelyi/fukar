# Profile "dotnet": any .NET (C#) backend repository, bug hunting (review).
# Sourced by run.sh and check.sh from the sandbox folder; REPO_DIR is the clone (absolute).
# For a second .NET project, copy this folder (cp -R profiles/dotnet profiles/<name>), set
# REPO and IMAGE below, and write its OVERVIEW.md and PROJECT_NOTES.md: notes are per project.

REPO=repos/dotnet                   # the clone pi works on, relative to the sandbox (PI_REPO overrides)
REPO_URL=                           # optional: what check.sh suggests cloning when it's missing
IMAGE=pi-sandbox-dotnet
CACHE_DIR=cache/dotnet-nuget        # NuGet's package cache, mounted at CACHE_TARGET
CACHE_TARGET=/home/pi/.nuget
REVIEW_COPY=1                       # review mode: pi works on a throwaway copy (builds write bin/ and obj/)
MAP_FLAVOR=dotnet
# .NET SDKs in the image besides 10.0 (the base image's). Each brings its runtime, so tests
# targeting that version run too. check.sh says when the repository needs one that's missing.
DOTNET_CHANNELS="11.0 8.0"

# Filled into rules/review.md:
WORK_NOTE='/work is a throwaway copy of the repository in review mode, deleted when the run ends'
PROD_CODE='production code (anything outside the test projects)'
MAP_DESC='the projects, their source files and the HTTP endpoints'
TOOLS='Tools: project(action: "build" | "test", path, filter) runs the build or tests with the right command and shortens the output; by hand: build "cd /work && dotnet build"; all tests "dotnet test" (the first run restores NuGet packages and compiles for minutes: use a long timeout); one test "dotnet test <test project folder> --filter FullyQualifiedName~<name>". If the root has several .sln files, name one. Add your failing test to the matching test project, and save a copy of every test file you add or change under /out/tests/ (same relative path): in review mode /work is deleted when the run ends. Compiler warnings and analyzer output are leads to check, not bugs by themselves.'

profile_build() {
  docker build -q -t "$IMAGE" --build-arg DOTNET_CHANNELS="$DOTNET_CHANNELS" "profiles/$PROFILE" >/dev/null
}

profile_prepare() {
  mkdir -p "$CACHE_DIR"
}

# "10.0 11.0 8.0": every SDK channel the image has.
dotnet_channels() {
  echo "10.0 $DOTNET_CHANNELS"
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
  PROJS=$(find "$REPO_DIR" \( -name bin -o -name obj -o -name node_modules -o -name .git \) -prune -o \
          \( -name '*.csproj' -o -name '*.fsproj' \) -print 2>/dev/null)
  if [ -z "$PROJS" ]; then
    fail "No .csproj in $REPO_DIR: is it a .NET repository?"
    return
  fi
  ok "$(printf '%s\n' "$PROJS" | wc -l | tr -d ' ') .NET projects"
  HAVE=$(dotnet_channels)
  # global.json pins an SDK: without it (or a roll-forward to a newer one) nothing builds.
  if [ -f "$REPO_DIR/global.json" ]; then
    WANT=$(sed -En 's/.*"version"[[:space:]]*:[[:space:]]*"([0-9]+\.[0-9]+)\.[^"]*".*/\1/p' "$REPO_DIR/global.json" | head -1)
    ROLL=$(sed -En 's/.*"rollForward"[[:space:]]*:[[:space:]]*"([A-Za-z]+)".*/\1/p' "$REPO_DIR/global.json" | head -1)
    if [ -z "$WANT" ]; then
      ok "global.json pins no SDK version"
    elif printf ' %s ' "$HAVE" | grep -q " $WANT "; then
      ok "SDK $WANT (pinned in global.json) is in the image"
    elif [ "$ROLL" = latestMajor ] || [ "$ROLL" = major ]; then
      ok "global.json asks for SDK $WANT and rolls forward to a newer major ($ROLL)"
    else
      fail "The repository pins .NET SDK $WANT in global.json; the image has $HAVE" \
           "fix: add $WANT to DOTNET_CHANNELS in profiles/$PROFILE/profile.sh (run.sh rebuilds the image)"
    fi
  fi
  # Target frameworks: tests need that runtime (net8.0 needs .NET 8, net9.0 needs .NET 9, ...).
  TFMS=$(printf '%s\n' "$PROJS" | while read -r p; do cat "$p"; done
         [ -f "$REPO_DIR/Directory.Build.props" ] && cat "$REPO_DIR/Directory.Build.props")
  TFMS=$(printf '%s' "$TFMS" | sed -En 's/.*<TargetFrameworks?>([^<]*)<.*/\1/p' | tr ';' '\n' \
         | sed -En 's/^[[:space:]]*net([0-9]+\.[0-9]+).*/\1/p' | sort -u)
  MISSING=
  for t in $TFMS; do
    printf ' %s ' "$HAVE" | grep -q " $t " || MISSING="$MISSING $t"
  done
  if [ -n "$MISSING" ]; then
    warn "Projects target .NET$MISSING, which the image lacks: their tests can't run" \
         "fix: add$MISSING to DOTNET_CHANNELS in profiles/$PROFILE/profile.sh (run.sh rebuilds the image)"
  elif [ -n "$TFMS" ]; then
    ok "Target frameworks: $(echo $TFMS | sed 's/[^ ]*/net&/g') (all in the image)"
  fi
  # Package feeds other than nuget.org (nuget.config): the proxy refuses them.
  FEEDS=$(find "$REPO_DIR" \( -name bin -o -name obj -o -name .git \) -prune -o -iname nuget.config -print 2>/dev/null \
          | while read -r f; do grep -hoiE 'https?://[^"/<]+' "$f"; done | sed -E 's#https?://##' \
          | grep -viE '^api\.nuget\.org$' | sort -u | tr '\n' ' ')
  if [ -n "$FEEDS" ]; then
    warn "nuget.config names other package feeds: $FEEDS" \
         "The proxy allows nuget.org only, so restoring from them fails. A public feed: add its host to" \
         "profiles/$PROFILE/allow.txt. A private one also needs a token inside the sandbox (not set up)."
  fi
  [ -f "profiles/$PROFILE/OVERVIEW.md" ] || info "No profiles/$PROFILE/OVERVIEW.md: pi gets the generated map only; 10-30 lines on what the system does and its layers save it exploring"
}
