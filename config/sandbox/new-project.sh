#!/bin/sh
# Sets up a profile for a new repository, asking as it goes: SETUP-MACOS.md steps 6-9 in one.
# Clones the repository into repos/<name> (a separate clone: the agent never sees the one you
# work in), picks the template (dotnet or ts) from what's in it, makes profiles/<name>, lets
# you write its OVERVIEW.md, runs ./check.sh and offers the first start.
#   ./new-project.sh                 asks for everything
#   ./new-project.sh <url or path>   starts with that repository
# Nothing is overwritten: an existing profile's name is refused; an existing clone of the same
# repository is reused.
set -e
START=$PWD
cd "$(dirname "$0")"
# A PI_REPO or PI_WRITE left set in this shell would point the check and the first start at
# another clone, or open it writable.
unset PI_REPO PI_WRITE
TEMPLATES="dotnet ts"

case ${1:-} in -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac

die() { printf '%s\n' "$*" >&2; exit 1; }
# ask "question" "default" -> the answer (the default when the answer is empty). At the end
# of the input (Ctrl-D, or a pipe that ran out) it stops the script instead of asking forever.
ask() {
  if [ -n "$2" ]; then printf '%s [%s]: ' "$1" "$2" >&2; else printf '%s: ' "$1" >&2; fi
  if ! IFS= read -r a; then
    [ -n "$a" ] || { printf '\n' >&2; return 1; }
  fi
  [ -n "$a" ] || a=$2
  printf '%s' "$a"
}
# confirm "question" "y|n" -> success for yes (the default when the answer is empty)
confirm() {
  if [ "$2" = y ]; then d='Y/n'; else d='y/N'; fi
  printf '%s [%s]: ' "$1" "$d" >&2
  IFS= read -r a || [ -n "$a" ] || { printf '\n' >&2; die "$NOINPUT"; }
  [ -n "$a" ] || a=$2
  case $a in [yY]*) return 0 ;; *) return 1 ;; esac
}
NOINPUT="No more input: stopped."
say() { printf '\n== %s\n' "$*" >&2; }

# --- 1. The repository ---------------------------------------------------------------------
say "The repository"
echo "Its clone URL (https://... or git@...), or the path of a checkout on this Mac. Either way" >&2
echo "the agent gets a fresh clone of its own, without your local files (.env and the like)." >&2
URL=${1:-}
while [ -z "$URL" ]; do URL=$(ask "Repository") || die "$NOINPUT"; done
case $URL in '~/'*) URL=$HOME/${URL#??} ;; esac
case $URL in *"'"*) die "A URL or path with a ' in it can't go into profile.sh." ;; esac
# A relative path is relative to where you ran this, not to the sandbox folder.
case $URL in /*|*://*|*@*:*) ;; *) [ -d "$START/$URL" ] && URL=$START/$URL ;; esac
if [ -d "$URL" ]; then
  URL=$(CDPATH= cd -- "$URL" && pwd -P)
  git -C "$URL" rev-parse --git-dir >/dev/null 2>&1 || die "$URL is a folder, but not a git repository."
elif ! printf '%s' "$URL" | grep -Eq '^([a-z+]+://|[^/]+@[^/:]+:)'; then
  die "$URL is neither a folder here nor a clone URL (https://..., ssh://..., git@host:...)."
fi

# --- 2. The profile's name -----------------------------------------------------------------
say "The profile's name"
echo "Lowercase letters and digits, joined by - or _ (run.sh's argument, the image and the" >&2
echo "folder names; Docker's rules for image names)." >&2
GUESS=$(basename "$URL" .git | tr 'A-Z' 'a-z' | sed -E 's/[^a-z0-9_-]+/-/g; s/_{3,}/__/g; s/[-_]*-[-_]*/-/g; s/^[-_]+//; s/[-_]+$//')
while :; do
  NAME=$(ask "Profile name" "$GUESS") || die "$NOINPUT"
  if ! printf '%s' "$NAME" | grep -Eqx '[a-z0-9]+((_|__|-+)[a-z0-9]+)*'; then
    echo "  '$NAME' won't do: lowercase letters and digits, joined by - or _ (not at the start or end)." >&2
  elif printf ' %s ' "$TEMPLATES" | grep -q " $NAME "; then
    echo "  '$NAME' is a template's name: pick another." >&2
  elif [ -e "profiles/$NAME" ]; then
    echo "  profiles/$NAME exists already: pick another name, or remove that folder first." >&2
  else
    break
  fi
done

# --- 3. The clone --------------------------------------------------------------------------
say "The clone"
CLONE=repos/$NAME
if [ -d "$CLONE/.git" ]; then
  # Only if it is a clone of the same repository: a leftover clone of another one would have
  # the agent review the wrong code under this profile.
  ORIGIN=$(git -C "$CLONE" remote get-url origin 2>/dev/null || true)
  if [ "$ORIGIN" != "$URL" ]; then
    die "$CLONE exists already, but it's a clone of ${ORIGIN:-a repository without an origin}, not $URL.
Pick another name, or move $CLONE away, then run this again."
  fi
  echo "$CLONE exists already ($(git -C "$CLONE" log -1 --format='%h, %cs' 2>/dev/null)): using it." >&2
elif [ -e "$CLONE" ]; then
  die "$CLONE exists but isn't a git clone: move it away, then run this again."
else
  mkdir -p repos
  echo "git clone $URL $CLONE" >&2
  git clone "$URL" "$CLONE" || die "The clone failed (above). Nothing else was changed."
fi

# --- 4. The template -----------------------------------------------------------------------
say "The template"
FOUND=$(find "$CLONE" \( -name .git -o -name node_modules -o -name bin -o -name obj \) -prune -o \
        \( -name '*.csproj' -o -name '*.fsproj' -o -name '*.sln' -o -name '*.slnx' -o -name package.json \) \
        -print 2>/dev/null)
HAS_DOTNET=0 HAS_TS=0
printf '%s\n' "$FOUND" | grep -Eq '\.(csproj|fsproj|sln|slnx)$' && HAS_DOTNET=1
printf '%s\n' "$FOUND" | grep -q '/package.json$' && HAS_TS=1
if [ $HAS_DOTNET = 1 ] && [ $HAS_TS = 0 ]; then
  GUESS=dotnet; echo "It has .NET projects: the dotnet template." >&2
elif [ $HAS_TS = 1 ] && [ $HAS_DOTNET = 0 ]; then
  GUESS=ts; echo "It has a package.json: the ts template (TypeScript/JavaScript)." >&2
elif [ $HAS_TS = 1 ]; then
  GUESS=dotnet; echo "It has both .NET projects and a package.json: one profile covers one of them." >&2
  echo "(For both, run this again with another name and pick the other template.)" >&2
else
  GUESS=; echo "Neither .NET projects nor a package.json found: the templates may not fit." >&2
fi
echo "  dotnet  a .NET (C#) backend: .NET SDKs 10, 11 and 8, dotnet build/test" >&2
echo "  ts      a TypeScript/JavaScript frontend: Node 24, npm/pnpm/yarn, Vitest/Jest (no browser)" >&2
while :; do
  TEMPLATE=$(ask "Template" "$GUESS") || die "$NOINPUT"
  printf ' %s ' "$TEMPLATES" | grep -q " $TEMPLATE " && [ -f "profiles/$TEMPLATE/profile.sh" ] && break
  echo "  dotnet or ts." >&2
done

# --- 5. The profile ------------------------------------------------------------------------
say "The profile"
# Only the template's own files: a template folder that has been run also holds a generated
# repo-map.md and a PROJECT_NOTES.md about its own clone.
mkdir "profiles/$NAME"
for f in profile.sh Dockerfile allow.txt map.py; do
  [ -f "profiles/$TEMPLATE/$f" ] && cp "profiles/$TEMPLATE/$f" "profiles/$NAME/"
done
# The URL is printed, not put through sub(): there an & would stand for the matched text.
NAME=$NAME TEMPLATE=$TEMPLATE URL=$URL awk '
  /^REPO=/     { sub(/^REPO=[^ ]*/, "REPO=repos/" ENVIRON["NAME"]) }
  /^IMAGE=/    { sub(/^IMAGE=[^ ]*/, "IMAGE=pi-sandbox-" ENVIRON["NAME"]) }
  /^REPO_URL=/ { rest = $0; sub(/^REPO_URL=[^ ]*/, "", rest); print "REPO_URL='\''" ENVIRON["URL"] "'\''" rest; next }
  NR == 1      { sub(/Profile "[^"]*"/, "Profile \"" ENVIRON["NAME"] "\" (from the " ENVIRON["TEMPLATE"] " template)") }
  { print }' "profiles/$TEMPLATE/profile.sh" > "profiles/$NAME/profile.sh"
grep -E '^(REPO|REPO_URL|IMAGE)=' "profiles/$NAME/profile.sh" | sed 's/  .*//; s/^/  /' >&2
echo "profiles/$NAME is yours: never committed (the sandbox's .gitignore)." >&2

# --- 6. The overview -----------------------------------------------------------------------
say "The overview (optional, recommended)"
echo "10-30 lines on what the system does and its layers, given to the agent at every start:" >&2
echo "it saves the model minutes of exploring. For example: what it is, the main folders or" >&2
echo "projects and how they depend on each other, how the tests run, what can't run here." >&2
OVERVIEW=profiles/$NAME/OVERVIEW.md
if confirm "Write it now?" y; then
  echo "Type it below; a line with only a . ends it (an empty overview is skipped)." >&2
  : > "$OVERVIEW.tmp"
  while IFS= read -r line || [ -n "$line" ]; do
    [ "$line" = . ] && break
    printf '%s\n' "$line" >> "$OVERVIEW.tmp"
  done
  if grep -q '[^[:space:]]' "$OVERVIEW.tmp"; then
    mv "$OVERVIEW.tmp" "$OVERVIEW"
    N=$(wc -l < "$OVERVIEW" | tr -d ' '); [ "$N" = 1 ] && N="1 line" || N="$N lines"
    echo "Saved: $OVERVIEW ($N; edit it any time)." >&2
  else
    echo "Skipped." >&2
  fi
  rm -f "$OVERVIEW.tmp"
else
  echo "Later: write $OVERVIEW (open -t $OVERVIEW opens it in TextEdit once it exists)." >&2
fi

# --- 7. Check ------------------------------------------------------------------------------
say "Checking the setup (./check.sh $NAME)"
if ./check.sh "$NAME"; then CHECK=0; else CHECK=1; fi

# --- 8. First start ------------------------------------------------------------------------
NEXT="Then:
  ./run.sh $NAME                        pi reviews (SETUP-MACOS.md step 10)
  PI_AGENT=soulforge ./run.sh $NAME     SoulForge instead (step 10a)
  export PI_PROFILE=$NAME               then ./run.sh and ./check.sh need no name"
if [ $CHECK = 1 ]; then
  printf '\nFix the FAILs above, then: ./check.sh %s\n%s\n' "$NAME" "$NEXT" >&2
  exit 1
fi
say "First start (SETUP-MACOS.md step 9)"
echo "It builds the sandbox image (a few minutes, a few GB) and opens a shell inside, without the" >&2
echo "model, so you can see the tests run before the agent spends time on them:" >&2
if [ "$TEMPLATE" = dotnet ]; then echo "  dotnet test, then exit" >&2; else echo "  npm test (or pnpm test / yarn test), then exit" >&2; fi
if confirm "Build and open the shell now?" y; then
  printf '%s\n\n' "$NEXT" >&2
  PI_SHELL=1 exec ./run.sh "$NAME"
fi
printf '\nLater: PI_SHELL=1 ./run.sh %s\n%s\n' "$NAME" "$NEXT" >&2
