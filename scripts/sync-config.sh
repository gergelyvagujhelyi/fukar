#!/bin/sh
# Copy the live setup's config files into config/ (the live setup stays where it is).
# Run after changing anything in ~/git/pi-sandbox, ~/bonsai or ~/.pi/agent, then review
# `git diff`. Only config and scripts are copied: no clone, caches, logs, generated repo
# maps, model or credentials, only the template profiles (TEMPLATES), and never a profile's
# PROJECT_NOTES.md or OVERVIEW.md (they describe the projects pi works on; local only, also
# gitignored). config/sandbox is rebuilt from scratch, so removed files go too.
set -e
cd "$(dirname "$0")/.."
SANDBOX="$HOME/git/pi-sandbox"
BONSAI="$HOME/bonsai"
HOSTPI="$HOME/.pi/agent"
TEMPLATES="dotnet ts"
SB=config/sandbox

rm -rf "$SB"
mkdir -p "$SB/egress" "$SB/codenav" "$SB/rules" "$SB/pi-agent/extensions" "$SB/soulforge" config/model-server config/host-pi
cp "$SANDBOX/run.sh" "$SANDBOX/check.sh" "$SANDBOX/entry.sh" "$SANDBOX/README.md" "$SANDBOX/.gitignore" "$SB/"
# Newer than the rest: a live sandbox set up before it has none (the repository's copy stays).
if [ -f "$SANDBOX/new-project.sh" ]; then cp "$SANDBOX/new-project.sh" "$SB/"; else git checkout -- "$SB/new-project.sh"; fi
cp "$SANDBOX/egress/Dockerfile" "$SANDBOX/egress/tinyproxy.conf" "$SB/egress/"
cp "$SANDBOX/rules/"*.md "$SB/rules/"
cp "$SANDBOX/codenav/codenav.py" "$SB/codenav/"
# Only the template profiles: your own are named after (and describe) your repositories.
for name in $TEMPLATES; do
  p="$SANDBOX/profiles/$name/"
  mkdir -p "$SB/profiles/$name"
  for f in profile.sh Dockerfile allow.txt map.py; do
    [ -f "$p$f" ] && cp "$p$f" "$SB/profiles/$name/"
  done
done
cp "$SANDBOX/pi-agent/models.json" "$SANDBOX/pi-agent/settings.json" "$SB/pi-agent/"
cp "$SANDBOX"/pi-agent/extensions/*.ts "$SB/pi-agent/extensions/"
cp "$SANDBOX/soulforge/config.json" "$SB/soulforge/"
cp "$BONSAI/bonsai.sh" config/model-server/
# Only if pi runs on the Mac too (the guide doesn't set that up; the repository's copy stays).
if [ -d "$HOSTPI" ]; then cp "$HOSTPI/models.json" "$HOSTPI/settings.json" config/host-pi/; fi
echo "copied; review with: git status && git diff"
