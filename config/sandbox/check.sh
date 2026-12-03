#!/bin/sh
# Checks that this Mac has everything ./run.sh needs for a profile, and says exactly what is
# missing and how to fix it. run.sh runs it first (quietly) and stops if something would fail.
#   ./check.sh <profile>        every check, with what's fine (or the profile in PI_PROFILE)
#   ./check.sh <profile> -q     only problems and warnings (what run.sh uses)
#   ./check.sh <profile> --sha  also check the model file's SHA-256 (~15 s)
# FAIL: run.sh or pi can't work until it's fixed. warn: something narrower won't work
# (say, the app's unit tests) or will work badly; pi still starts.
cd "$(dirname "$0")"
SANDBOX=$PWD
QUIET=0 SHA=0 PROFILE=${PI_PROFILE:-}
for a in "$@"; do
  case $a in
    -q|--quiet) QUIET=1 ;;
    --sha) SHA=1 ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $a (try --help)" >&2; exit 2 ;;
    *) PROFILE=$a ;;
  esac
done
if [ -z "$PROFILE" ]; then
  echo "Which profile? ./check.sh <profile>, or set PI_PROFILE. Profiles: $(ls profiles | tr '\n' ' ')" >&2
  exit 2
elif [ ! -f "profiles/$PROFILE/profile.sh" ]; then
  echo "No profile named '$PROFILE'. Profiles: $(ls profiles | tr '\n' ' ')" >&2
  exit 2
fi
. "profiles/$PROFILE/profile.sh"
REPO_DIR=${PI_REPO:-$REPO}
case $REPO_DIR in /*) ;; *) REPO_DIR=$PWD/$REPO_DIR ;; esac

BONSAI="$HOME/bonsai"
MODEL="$BONSAI/models/Ternary-Bonsai-2.5-27B-PQ2_0.gguf"
MODEL_BYTES=7253354848
MODEL_SHA=103a11c94324029d8bae3f8152f30bba414730064cfb77438f8589db72e1aa85
LLAMA_TAG=prism-b12178-03ec600
GIB=1073741824

FAILS=0 WARNS=0
ok()   { [ $QUIET = 1 ] || printf '  ok    %s\n' "$1"; }
info() { [ $QUIET = 1 ] || printf '  info  %s\n' "$1"; }
fail() { FAILS=$((FAILS + 1)); printf '  FAIL  %s\n' "$1"; shift; for l in "$@"; do printf '        %s\n' "$l"; done; }
warn() { WARNS=$((WARNS + 1)); printf '  warn  %s\n' "$1"; shift; for l in "$@"; do printf '        %s\n' "$l"; done; }
section() { [ $QUIET = 1 ] || printf '\n%s\n' "$1"; }
gb() { awk -v b="$1" 'BEGIN { printf "%.1f GB", b / 1073741824 }'; }

[ $QUIET = 1 ] || echo "Checking what ./run.sh $PROFILE needs on this Mac ($SANDBOX)"

# --- The Mac ----------------------------------------------------------------------------
section "Mac"
if [ "$(uname -s)" != Darwin ] || [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != 1 ]; then
  fail "Not an Apple Silicon Mac" \
       "Bonsai's model file (PQ2_0) and PrismML's llama.cpp build here are for Apple Silicon Macs only."
else
  ok "Apple Silicon ($(sysctl -n machdep.cpu.brand_string 2>/dev/null)), macOS $(sw_vers -productVersion)"
fi
MEM=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
if [ "$MEM" -lt $((24 * GIB)) ]; then
  fail "$(gb "$MEM") of memory; this setup needs 24 GB" \
       "The model server takes ~11.3 GB of GPU memory (macOS gives the GPU ~2/3 of the total) and Docker 4 GB more."
else
  ok "$(gb "$MEM") of memory"
fi
FREE=$(( $(df -k "$SANDBOX" | awk 'NR == 2 { print $4 }') * 1024 ))
if [ "$FREE" -lt $((15 * GIB)) ]; then
  warn "Only $(gb "$FREE") free on disk" \
       "A first setup takes ~12 GB per profile: the model 7.3 GB (once), a Docker image ~3 GB, package downloads 1-2 GB."
else
  ok "$(gb "$FREE") free on disk"
fi

# --- Docker -------------------------------------------------------------------------------
section "Docker"
DOCKER_UP=0
if ! command -v docker >/dev/null 2>&1; then
  if [ -d /Applications/Docker.app ]; then
    fail "Docker Desktop is installed but the docker command isn't on PATH" \
         "fix: start Docker Desktop once (open -a Docker), then open a new terminal;" \
         "     or add /Applications/Docker.app/Contents/Resources/bin to PATH"
  else
    fail "Docker Desktop is not installed" \
         "fix: install Docker Desktop for Mac (Apple silicon): https://docs.docker.com/desktop/setup/install/mac-install/" \
         "     or: brew install --cask docker   then start it once: open -a Docker"
  fi
elif ! docker info >/dev/null 2>&1; then
  fail "Docker Desktop is not running" \
       "fix: open -a Docker   (wait until it says \"Engine running\", then run this again)"
else
  DOCKER_UP=1
  set -- $(docker info --format '{{.MemTotal}} {{.NCPU}} {{.ServerVersion}}' 2>/dev/null)
  DMEM=${1:-0} DCPU=${2:-0} DVER=${3:-?}
  ok "Docker $DVER is running"
  # run.sh gives pi's container 3 GB; the two proxies need a little more.
  if [ "$DMEM" -lt $((3 * GIB + GIB / 2)) ]; then
    fail "Docker's VM has $(gb "$DMEM") of memory; pi's container needs 3 GB plus a little for the proxies" \
         "fix: Docker Desktop > Settings > Resources > Memory limit: 4 GB, Apply & restart"
  elif [ "$DMEM" -gt $((6 * GIB)) ] && [ "$MEM" -lt $((32 * GIB)) ]; then
    warn "Docker's VM has $(gb "$DMEM") of memory: with the model server's 11.3 GB macOS will swap" \
         "Docker's VM keeps what it once used until it restarts; 4 GB is enough for pi and builds." \
         "fix: Docker Desktop > Settings > Resources > Memory limit: 4 GB, Apply & restart"
  else
    ok "Docker's VM has $(gb "$DMEM") of memory"
  fi
  if [ "$DCPU" -lt 6 ]; then
    fail "Docker's VM has $DCPU CPUs; run.sh starts pi with --cpus 6, which Docker refuses" \
         "fix: Docker Desktop > Settings > Resources > CPU limit: 6 or more, Apply & restart"
  else
    ok "Docker's VM has $DCPU CPUs"
  fi
fi

# --- The model server (~/bonsai) --------------------------------------------------------
section "Model server ($BONSAI)"
SETUP_HINT="(setup: step 4 of SETUP-MACOS.md in the fukar repo)"
HEALTH=$(curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/health 2>/dev/null)
if [ "$HEALTH" = 200 ]; then
  if curl -s -m 3 http://127.0.0.1:8080/v1/models 2>/dev/null | grep -q bonsai-2.5-27b; then
    ok "Bonsai is running on 127.0.0.1:8080 (stop it with ~/bonsai/bonsai.sh stop to free ~11 GB)"
  else
    fail "Something else answers on port 8080, not Bonsai" \
         "fix: stop it (see: lsof -nP -iTCP:8080 -sTCP:LISTEN); run.sh would talk to it instead of Bonsai"
  fi
elif lsof -nP -iTCP:8080 -sTCP:LISTEN >/dev/null 2>&1 && ! [ -f "$BONSAI/llama-server.pid" ]; then
  fail "Port 8080 is taken by another program, so Bonsai can't start" \
       "see: lsof -nP -iTCP:8080 -sTCP:LISTEN"
else
  info "Bonsai isn't running; run.sh starts it (~11.3 GB until ~/bonsai/bonsai.sh stop)"
fi
if [ -x "$BONSAI/bonsai.sh" ]; then
  ok "~/bonsai/bonsai.sh"
else
  fail "~/bonsai/bonsai.sh is missing (run.sh starts the model with it)" \
       "fix, from the fukar repo: mkdir -p ~/bonsai/models ~/bonsai/logs ~/bonsai/dl" \
       "     cp config/model-server/bonsai.sh ~/bonsai/ && chmod +x ~/bonsai/bonsai.sh"
fi
if [ ! -e "$BONSAI/bin/llama-server" ]; then
  fail "PrismML's llama.cpp is missing (~/bonsai/bin/llama-server) $SETUP_HINT" \
       "fix: mkdir -p ~/bonsai/dl && cd ~/bonsai/dl" \
       "     curl -fLO https://github.com/PrismML-Eng/llama.cpp/releases/download/$LLAMA_TAG/llama-$LLAMA_TAG-bin-macos-arm64.tar.gz" \
       "     shasum -a 256 llama-$LLAMA_TAG-bin-macos-arm64.tar.gz   # 94d791a4ad9d6ea0c9884929830352397af8274ca107afab497b1de0147bf99b" \
       "     cd ~/bonsai && tar -xzf dl/llama-$LLAMA_TAG-bin-macos-arm64.tar.gz && ln -sfn llama-$LLAMA_TAG bin"
elif ! V=$("$BONSAI/bin/llama-server" --version 2>&1 | grep -m1 '^version'); then
  fail "~/bonsai/bin/llama-server is there but doesn't run" \
       "If it was downloaded with a browser, macOS blocks it: xattr -dr com.apple.quarantine ~/bonsai/llama-$LLAMA_TAG" \
       "Otherwise download it again with curl (see README section 3)."
else
  ok "llama-server ($V)"
fi
if [ ! -f "$MODEL" ]; then
  fail "The model file is missing: $MODEL (7.25 GB) $SETUP_HINT" \
       "fix: mkdir -p ~/bonsai/models && cd ~/bonsai/models && curl -fL -C - -o Ternary-Bonsai-2.5-27B-PQ2_0.gguf \\" \
       "       https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-PQ2_0.gguf"
else
  SIZE=$(stat -f %z "$MODEL")
  if [ "$SIZE" != $MODEL_BYTES ]; then
    fail "The model file is $SIZE bytes, not $MODEL_BYTES: the download is incomplete or a different file" \
         "fix (resumes the download): cd ~/bonsai/models && curl -fL -C - -o Ternary-Bonsai-2.5-27B-PQ2_0.gguf \\" \
         "       https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-PQ2_0.gguf"
  elif [ $SHA = 1 ]; then
    [ $QUIET = 1 ] || ! [ -t 1 ] || printf '        checking the SHA-256 ...\r'
    if [ "$(shasum -a 256 "$MODEL" | cut -d' ' -f1)" = $MODEL_SHA ]; then
      ok "Model file, 7.25 GB, SHA-256 matches     "
    else
      fail "The model file's SHA-256 doesn't match: it's damaged" \
           "fix: rm \"$MODEL\" and download it again (see README section 3)"
    fi
  else
    ok "Model file, 7.25 GB (./check.sh --sha also checks its SHA-256)"
  fi
fi

# --- The sandbox (this folder) ----------------------------------------------------------
section "Sandbox ($SANDBOX)"
MISSING=
for f in run.sh entry.sh rules/review.md egress/Dockerfile egress/tinyproxy.conf \
         pi-agent/models.json pi-agent/settings.json pi-agent/extensions/codenav.ts \
         pi-agent/extensions/search.ts pi-agent/extensions/project.ts \
         pi-agent/extensions/squeeze.ts pi-agent/extensions/read-guard.ts codenav/codenav.py \
         soulforge/config.json \
         "profiles/$PROFILE/Dockerfile" "profiles/$PROFILE/allow.txt"; do
  [ -f "$f" ] || MISSING="$MISSING $f"
done
if [ -n "$MISSING" ]; then
  fail "Sandbox files missing:$MISSING" \
       "fix, from the fukar repo: cp -R config/sandbox/. \"$SANDBOX/\""
else
  ok "Sandbox files"
fi
[ -f "profiles/$PROFILE/PROJECT_NOTES.md" ] || info "No profiles/$PROFILE/PROJECT_NOTES.md yet (local, gitignored): run.sh starts an empty one; add what runs rule out"
if [ $DOCKER_UP = 1 ]; then
  if docker image inspect "$IMAGE" >/dev/null 2>&1; then
    ok "Docker image $IMAGE is built"
  else
    info "Docker image $IMAGE isn't built yet: the first ./run.sh $PROFILE builds it (several minutes, a few GB)"
  fi
fi

section "Profile $PROFILE (profiles/$PROFILE)"
profile_check

# --- Result -----------------------------------------------------------------------------
if [ $FAILS -gt 0 ]; then
  printf '\n%s problem(s) to fix before ./run.sh can work' "$FAILS"
  [ $WARNS -gt 0 ] && printf ', %s warning(s)' "$WARNS"
  printf '.\n'
  exit 1
elif [ $WARNS -gt 0 ]; then
  printf '\nReady to run, with %s warning(s) above.\n' "$WARNS"
else
  [ $QUIET = 1 ] || printf '\nAll set: ./run.sh %s\n' "$PROFILE"
fi
exit 0
