#!/bin/sh
# Start pi in the sandbox with one of the profiles in profiles/ (each: one repository and
# its tools). The profile is the first argument, or PI_PROFILE when that's set.
#   ./run.sh <profile> [pi arguments]   e.g. ./run.sh dotnet, ./run.sh ts -c, ./run.sh ts --help
#   PI_WRITE=1 ./run.sh <profile>       write mode: pi may edit the clone and add tests; .git stays read-only
#   PI_REPO=<path> ./run.sh <profile>   another clone than the profile's REPO
#   PI_SHELL=1 ./run.sh <profile>       a shell in the sandbox instead of pi (no model needed)
#   PI_AGENT=soulforge ./run.sh <profile> [SoulForge arguments]   SoulForge instead of pi, same
#                                       sandbox, model and rules; e.g. --headless "<task>" for no TUI
# Review mode (default): pi can't change the clone (it's mounted read-only, or, for profiles
# whose builds write into it, pi works on a throwaway copy). Reports go to out/<profile>/.
# Network: the model server through pi-llama-proxy, and the profile's package servers (its
# allow.txt) through pi-egress-proxy. No other internet, no adb, nothing on the Mac or the LAN.
set -e
cd "$(dirname "$0")"
PROFILES=$(ls profiles | tr '\n' ' ')
if [ -n "$1" ] && [ -f "profiles/$1/profile.sh" ]; then
  PROFILE=$1; shift
elif [ -n "$1" ] && printf '%s' "$1" | grep -Eqx '[a-z0-9][a-z0-9_-]*'; then
  echo "No profile named '$1'. Profiles: $PROFILES" >&2
  exit 1
elif [ -n "$PI_PROFILE" ] && [ -f "profiles/$PI_PROFILE/profile.sh" ]; then
  PROFILE=$PI_PROFILE
else
  echo "Which profile? ./run.sh <profile> [pi arguments], or set PI_PROFILE. Profiles: $PROFILES" >&2
  exit 1
fi
. "profiles/$PROFILE/profile.sh"
AGENT=${PI_AGENT:-pi}
case $AGENT in pi|soulforge) ;; *) echo "PI_AGENT is pi (the default) or soulforge, not '$AGENT'" >&2; exit 1 ;; esac
# SoulForge keeps its index and memory in the project's .soulforge/ and stops if it can't create
# it, so it can't run on a read-only clone: in review mode it always gets the throwaway copy.
if [ "$AGENT" = soulforge ] && [ "$PI_WRITE" != 1 ] && [ "$REVIEW_COPY" != 1 ]; then
  REVIEW_COPY=1
  WORK_NOTE='/work is a throwaway copy of the repository in review mode, deleted when the run ends'
fi
REPO_DIR=${PI_REPO:-$REPO}
case $REPO_DIR in /*) ;; *) REPO_DIR=$PWD/$REPO_DIR ;; esac

# Stops here, saying what's missing and how to fix it, if this Mac isn't set up (./check.sh shows all).
./check.sh "$PROFILE" -q || { echo "Fix the above, then run ./run.sh again (./check.sh $PROFILE lists every check)." >&2; exit 1; }

docker image inspect "$IMAGE" >/dev/null 2>&1 \
  || echo "Building the $PROFILE sandbox image (first time: several minutes, a few GB) ..." >&2
profile_build
docker build -q -t pi-egress-proxy --build-context allow="profiles/$PROFILE" egress >/dev/null

docker network inspect pi-internal >/dev/null 2>&1 \
  || docker network create --internal pi-internal >/dev/null
# The model: Ternary Bonsai 2.5 27B on PrismML's llama.cpp, on the Mac at 127.0.0.1:8080
# (~/bonsai/bonsai.sh). Start it if it isn't up; it keeps ~11 GB until ~/bonsai/bonsai.sh stop.
if [ "$PI_SHELL" != 1 ]; then
  curl -sf http://127.0.0.1:8080/health >/dev/null 2>&1 || "$HOME/bonsai/bonsai.sh" start
fi
if ! docker ps --format '{{.Names}}' | grep -qx pi-llama-proxy; then
  docker rm -f pi-llama-proxy >/dev/null 2>&1 || true
  # The only way from pi-internal to the Mac: the model server's port, as llama.internal
  docker run -d --name pi-llama-proxy --restart unless-stopped alpine/socat \
    tcp-listen:8080,fork,reuseaddr tcp:host.docker.internal:8080 >/dev/null
  docker network connect --alias llama.internal pi-internal pi-llama-proxy
fi
# Recreate the egress proxy when its image changed (another profile, or an edited allow.txt).
if [ "$(docker inspect -f '{{.Image}}' pi-egress-proxy 2>/dev/null)" != "$(docker image inspect -f '{{.Id}}' pi-egress-proxy)" ]; then
  docker rm -f pi-egress-proxy >/dev/null 2>&1 || true
  docker run -d --name pi-egress-proxy --restart unless-stopped pi-egress-proxy >/dev/null
  docker network connect --alias proxy.internal pi-internal pi-egress-proxy
fi

OUT=out/$PROFILE
mkdir -p "$OUT" "$CACHE_DIR"
# PROJECT_NOTES.md is local (gitignored: it describes the project), so a fresh clone has none.
NOTES=profiles/$PROFILE/PROJECT_NOTES.md
if [ ! -f "$NOTES" ]; then
  cat > "$NOTES" <<'NOTES'
## Project notes: already checked (curated by the owner; read before you start)

Earlier runs checked these. Don't spend time on them again unless the code changed;
build on them instead. Each entry: what, the verdict, and why.

Nothing checked yet.
NOTES
fi
profile_prepare

# Repo map (codenav/, or the profile's own map.py), made fresh from the clone at every start,
# in a throwaway container with no network, plus the profile's short hand-written OVERVIEW.md.
# pi gets it with its instructions, so it doesn't spend its first minutes exploring (Bonsai
# reads only ~50 tokens/s). Copy kept in profiles/<profile>/repo-map.md.
if [ -f "profiles/$PROFILE/map.py" ]; then
  MAP_CMD="/opt/profile/map.py /opt/profile/OVERVIEW.md"
else
  MAP_CMD="/opt/codenav/codenav.py map $MAP_FLAVOR /opt/profile/OVERVIEW.md"
fi
docker run --rm --network none -v "$REPO_DIR:/work:ro" -v "$PWD/codenav:/opt/codenav:ro" \
  -v "$PWD/profiles/$PROFILE:/opt/profile:ro" --entrypoint python3 "$IMAGE" \
  $MAP_CMD > "profiles/$PROFILE/repo-map.md"

# pi's rules: rules/review.md with the profile's values filled in, then the profile's
# PROJECT_NOTES.md (what earlier runs checked and ruled out, curated by hand from the checked
# results; pi suggests entries in its report but can't write the file: it isn't mounted),
# then the repo map. gpt-oss:20b kept calling a "search" tool that wasn't there and ending its
# turn early; pi's read-only grep/find/ls and the keep-going rule stay for any model.
# {{NAV}}: how to read less with the agent's own tools (pi: the codenav extension; SoulForge: its
# read and navigate tools; its project tool takes action and cwd but no path or filter, and
# --headless runs offer only its core tools, without navigate).
PI_DEFAULTS='--tools +grep,+find,+ls'
if [ "$AGENT" = soulforge ]; then
  NAV='Before reading a whole source file, read only what you need: one function with read (files: [{path, target: "function", name}]) or a line range; the soul map above shows where symbols are. To see who calls something, use navigate(action: "references", symbol) if you have it, otherwise grep. The project tool takes action and cwd, with no path or filter: to run one test, run its command with shell.'
  # The profile's TOOLS gives pi's project(action: ..., path, filter): SoulForge's is (action, cwd).
  TOOLS=$(printf '%s' "$TOOLS" | sed -E 's/project\((action: [^,)]*), path, filter\)/project(\1, cwd)/g')
else
  NAV='Before reading a whole source file, use outline(file) and read single functions with show(name); use callers(name) to see who calls something.'
fi
PI_RULES=$(WORK_NOTE=$WORK_NOTE PROD_CODE=$PROD_CODE MAP_DESC=$MAP_DESC TOOLS=$TOOLS NAV=$NAV awk '
  function fill(s, k, v,   i) { while ((i = index(s, k)) > 0) s = substr(s, 1, i - 1) v substr(s, i + length(k)); return s }
  { s = $0
    s = fill(s, "{{WORK_NOTE}}", ENVIRON["WORK_NOTE"]); s = fill(s, "{{PROD_CODE}}", ENVIRON["PROD_CODE"])
    s = fill(s, "{{MAP_DESC}}", ENVIRON["MAP_DESC"]); s = fill(s, "{{TOOLS}}", ENVIRON["TOOLS"])
    s = fill(s, "{{NAV}}", ENVIRON["NAV"])
    print s }' rules/review.md)
PI_RULES="$PI_RULES

$(cat "profiles/$PROFILE/PROJECT_NOTES.md" 2>/dev/null)

$(cat "profiles/$PROFILE/repo-map.md")"

# pi gets the rules as arguments. SoulForge gets them in SF_RULES (entry.sh writes them to its
# global instruction file), its config (soulforge/config.json: the model server, no telemetry,
# web search or helper agents) and the profile's sessions folder: SoulForge keeps sessions in the
# project's .soulforge/sessions, which would go with the throwaway copy or volume.
if [ "$AGENT" = pi ]; then
  set -- $PI_DEFAULTS --append-system-prompt "$PI_RULES" "$@"
fi

if [ "$PI_WRITE" = 1 ]; then
  # MASK_DIRS (profile): folders of the clone hidden behind a throwaway volume, e.g. node_modules,
  # so installing Linux packages doesn't replace the Mac's. SoulForge keeps its index and memory
  # in the project's .soulforge/: a throwaway volume too, so nothing of it lands in the clone.
  MASKS=
  [ "$AGENT" = soulforge ] && MASK_DIRS="${MASK_DIRS:-} .soulforge"
  for d in ${MASK_DIRS:-}; do MASKS="$MASKS --mount type=volume,dst=/work/$d"; done
  set -- -v "$REPO_DIR:/work" -v "$REPO_DIR/.git:/work/.git:ro" $MASKS "$IMAGE" "$@"
elif [ "$REVIEW_COPY" = 1 ]; then
  set -- -v "$REPO_DIR:/src:ro" "$IMAGE" "$@"
else
  set -- -v "$REPO_DIR:/work:ro" "$IMAGE" "$@"
fi
if [ "$AGENT" = soulforge ]; then
  export SF_RULES=$PI_RULES
  # Per profile; another clone (PI_REPO) gets its own folder, so sessions about one codebase
  # don't show up for another.
  SESSIONS=soulforge/sessions/$PROFILE
  [ -n "$PI_REPO" ] && SESSIONS="$SESSIONS-$(basename "$REPO_DIR")"
  mkdir -p "$SESSIONS"
  set -- -e SF_RULES -v "$PWD/soulforge/config.json:/opt/soulforge/config.json:ro" \
    -v "$PWD/$SESSIONS:/work/.soulforge/sessions" "$@"
else
  set -- -v "$PWD/pi-agent:/home/pi/.pi/agent" "$@"
fi

exec docker run --rm -it --name pi-sandbox --network pi-internal \
  --memory 3g --cpus 6 \
  -e HTTP_PROXY=http://proxy.internal:8888 -e HTTPS_PROXY=http://proxy.internal:8888 \
  -e http_proxy=http://proxy.internal:8888 -e https_proxy=http://proxy.internal:8888 \
  -e NO_PROXY=localhost,127.0.0.1,llama.internal -e no_proxy=localhost,127.0.0.1,llama.internal \
  -e PI_SHELL="${PI_SHELL:-0}" -e PI_SETUP="${SETUP_CMD:-}" -e PI_SETUP_LABEL="${SETUP_LABEL:-}" \
  -e PI_AGENT="$AGENT" \
  -v "$PWD/$OUT:/out" \
  -v "$PWD/$CACHE_DIR:$CACHE_TARGET" \
  -v "$PWD/codenav:/opt/codenav:ro" \
  -v "$PWD/entry.sh:/opt/pi-entry.sh:ro" \
  --entrypoint /opt/pi-entry.sh \
  "$@"
