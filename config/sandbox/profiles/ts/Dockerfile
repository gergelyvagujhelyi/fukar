# Sandbox image for TypeScript/JavaScript frontends (profile "ts"): Node with npm, pnpm and
# yarn (corepack), pi, SoulForge (the other agent, PI_AGENT=soulforge), and what the code
# navigation tools need (Python, ripgrep). Unit and
# component tests only (Vitest/Jest with jsdom or happy-dom): no browser in the image.
# No network but the model server (pi-llama-proxy) and the npm/yarn registries
# (pi-egress-proxy, profiles/ts/allow.txt); package caches stay in the mounted cache folder.
ARG NODE_MAJOR=24
FROM node:${NODE_MAJOR}-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 ripgrep fd-find git ca-certificates \
 && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
 && rm -rf /var/lib/apt/lists/*

RUN npm install -g @earendil-works/pi-coding-agent@1.6.0 && npm cache clean --force \
 && corepack enable pnpm yarn

# SoulForge runs on Bun. Its code intelligence uses a language server, typescript-language-server
# here, found on PATH: installed while building, since SoulForge's own installer downloads from
# GitHub. It uses the repository's own TypeScript when node_modules has one.
ARG BUN_VERSION=1.3.14
RUN npm install -g --allow-scripts=bun bun@$BUN_VERSION typescript-language-server@5 typescript@5 && npm cache clean --force

# Tests run once, not in watch mode (CI); caches in ~/.cache (mounted; pnpm's store is under
# XDG_DATA_HOME); Node's own fetch, which corepack uses, goes through the proxy too
# (NODE_USE_ENV_PROXY); corepack fetches the pnpm/yarn version a repository asks for and never
# pins one into package.json; browser downloads skipped (they'd be refused anyway); no
# telemetry, update or audit calls.
ENV CI=true NODE_USE_ENV_PROXY=1 \
    npm_config_cache=/home/pi/.cache/npm XDG_DATA_HOME=/home/pi/.cache/xdg-data \
    YARN_CACHE_FOLDER=/home/pi/.cache/yarn YARN_GLOBAL_FOLDER=/home/pi/.cache/yarn-berry \
    COREPACK_HOME=/home/pi/.cache/corepack COREPACK_ENABLE_DOWNLOAD_PROMPT=0 COREPACK_ENABLE_AUTO_PIN=0 \
    YARN_HTTP_PROXY=http://proxy.internal:8888 YARN_HTTPS_PROXY=http://proxy.internal:8888 \
    YARN_ENABLE_TELEMETRY=0 NEXT_TELEMETRY_DISABLED=1 \
    npm_config_update_notifier=false npm_config_fund=false npm_config_audit=false \
    PUPPETEER_SKIP_DOWNLOAD=1 CYPRESS_INSTALL_BINARY=0 PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1

# node:*-slim already has a user "node" (uid 1000); pi gets its own. /work/node_modules and
# /work/.soulforge exist so the throwaway volumes run.sh puts there in write mode (MASK_DIRS,
# SoulForge's index) are pi's, not root's. git ignores .soulforge everywhere: otherwise
# SoulForge adds it to the repository's .gitignore.
RUN useradd -m pi && git config --system --add safe.directory /work \
 && printf '.soulforge\n' > /etc/gitexclude && git config --system core.excludesFile /etc/gitexclude \
 && mkdir -p /work/node_modules /work/.soulforge /home/pi/.cache \
 && chown pi /work /work/node_modules /work/.soulforge /home/pi/.cache

# SoulForge, installed with HOME=/home/pi: its install puts native libraries in ~/.soulforge.
# No telemetry ping (it would be refused anyway).
ARG SOULFORGE_VERSION=2.20.25
RUN HOME=/home/pi npm install -g --cache /tmp/npm-cache --allow-scripts=@proxysoul/soulforge @proxysoul/soulforge@$SOULFORGE_VERSION && rm -rf /tmp/npm-cache \
 && mkdir -p /home/pi/.soulforge/sessions && chown -R pi /home/pi/.soulforge
ENV SOULFORGE_TELEMETRY=0 DO_NOT_TRACK=1 SOULFORGE_NO_PROMPT=1
USER pi
WORKDIR /work
ENTRYPOINT ["pi"]
