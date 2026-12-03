#!/bin/sh
# Entry point of every sandbox container (mounted read-only at /opt/pi-entry.sh by run.sh).
# Profiles with REVIEW_COPY=1 (dotnet) mount the clone read-only at /src in review mode;
# it's copied to /work so builds and tests can write (bin/, obj/) and pi can add a test.
# The copy lives only in this container: nothing reaches the clone on the Mac.
# PI_SETUP: the profile's setup command, run in /work first. PI_SHELL=1 starts a shell
# instead of pi (for looking around; no model needed). PI_AGENT=soulforge starts SoulForge
# instead of pi, with its config (/opt/soulforge/config.json) and the rules (SF_RULES).
set -e
if [ "$PI_AGENT" = soulforge ] && [ "$PI_SHELL" != 1 ] && ! command -v soulforge >/dev/null; then
  echo "SoulForge isn't in this image: add it to the profile's Dockerfile (see profiles/dotnet/Dockerfile)." >&2
  exit 1
fi
if [ -d /src ]; then
  # Left out: build output (.NET bin/ obj/ TestResults/) and node_modules (the Mac's has macOS
  # binaries; the setup installs Linux ones). Any folder with one of these names, at any depth.
  # Also .soulforge/: a SoulForge index or memory from elsewhere would describe other code.
  echo "Review mode: copying the repository to a throwaway /work (bin/, obj/, node_modules/ left out) ..." >&2
  tar -C /src --exclude=bin --exclude=obj --exclude=TestResults --exclude=node_modules \
    --exclude=.soulforge -cf - . | tar -C /work -xf -
fi
cd /work
# The profile's setup (SETUP_CMD in profile.sh, e.g. installing a frontend's dependencies),
# so pi starts ready to run tests. Its output goes to /out/setup.log; a failure doesn't stop pi.
if [ -n "$PI_SETUP" ]; then
  echo "Setup: $PI_SETUP_LABEL (log: out/<profile>/setup.log) ..." >&2
  if sh -c "$PI_SETUP" >/out/setup.log 2>&1; then
    echo "Setup done." >&2
  else
    echo "Setup FAILED; last lines of out/<profile>/setup.log:" >&2
    tail -15 /out/setup.log >&2
    echo "pi starts anyway (it can read /out/setup.log)." >&2
  fi
fi
if [ "$PI_SHELL" = 1 ]; then
  exec bash
fi
if [ "$PI_AGENT" = soulforge ]; then
  # A fresh copy each run: SoulForge rewrites its config.json, and the committed one stays as it is.
  # The rules go in as a global instruction file (~/.soulforge/SOULFORGE.md).
  cp /opt/soulforge/config.json "$HOME/.soulforge/config.json"
  printf '%s\n' "$SF_RULES" > "$HOME/.soulforge/SOULFORGE.md"
  unset SF_RULES
  exec soulforge "$@"
fi
exec pi "$@"
