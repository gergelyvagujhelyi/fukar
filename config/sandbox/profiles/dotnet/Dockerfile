# Sandbox image for .NET repositories (profile "dotnet"): the .NET SDKs, pi, SoulForge (the
# other agent, PI_AGENT=soulforge), and what the code navigation tools need (Python, ripgrep). No network but the model server (pi-llama-proxy) and
# nuget.org (pi-egress-proxy, profiles/dotnet/allow.txt); packages stay in the mounted cache.
FROM mcr.microsoft.com/dotnet/sdk:10.0

# Node 24 (for pi) copied from the official image
COPY --from=node:24-slim /usr/local/bin/node /usr/local/bin/node
COPY --from=node:24-slim /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 ripgrep fd-find git \
 && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
 && rm -rf /var/lib/apt/lists/*

RUN npm install -g @earendil-works/pi-coding-agent@1.6.0 && npm cache clean --force

# SoulForge runs on Bun. Its code intelligence uses a language server, csharp-ls here, found on
# PATH: installed while building, since SoulForge's own installer downloads from GitHub.
# csharp-ls 0.28 runs on .NET 10 (the base image's); 0.29 needs .NET 11.
ARG BUN_VERSION=1.3.14
ARG CSHARP_LS_VERSION=0.28.0
RUN npm install -g --allow-scripts=bun bun@$BUN_VERSION && npm cache clean --force \
 && dotnet tool install --tool-path /opt/lsp csharp-ls --version $CSHARP_LS_VERSION >/dev/null \
 && /opt/lsp/csharp-ls --version
ENV PATH=$PATH:/opt/lsp

# More SDKs next to the base image's 10.0 (DOTNET_CHANNELS in profile.sh): a repository's
# global.json or target framework may need them. Downloaded while building, not at run time.
ARG DOTNET_CHANNELS="11.0 8.0"
RUN curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh \
 && for c in $DOTNET_CHANNELS; do bash /tmp/dotnet-install.sh --channel "$c" --install-dir /usr/share/dotnet --no-path >/dev/null; done \
 && rm /tmp/dotnet-install.sh && dotnet --list-sdks

# No telemetry or update checks (they'd be refused anyway); certificate revocation checks of
# signed packages offline (the CAs' servers aren't on the allowlist); no MSBuild nodes left over.
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE=1 \
    DOTNET_GENERATE_ASPNET_CERTIFICATE=false NUGET_CERT_REVOCATION_MODE=offline \
    MSBUILDDISABLENODEREUSE=1

# /work/.soulforge exists so the throwaway volume run.sh puts there (SoulForge, write mode) is pi's.
# git ignores .soulforge everywhere: otherwise SoulForge adds it to the repository's .gitignore.
RUN useradd -m pi && git config --system --add safe.directory /work \
 && printf '.soulforge\n' > /etc/gitexclude && git config --system core.excludesFile /etc/gitexclude \
 && mkdir -p /work/.soulforge && chown pi /work /work/.soulforge

# SoulForge, installed with HOME=/home/pi: its install puts native libraries in ~/.soulforge.
# No telemetry ping (it would be refused anyway).
ARG SOULFORGE_VERSION=2.20.25
RUN HOME=/home/pi npm install -g --cache /tmp/npm-cache --allow-scripts=@proxysoul/soulforge @proxysoul/soulforge@$SOULFORGE_VERSION && rm -rf /tmp/npm-cache \
 && mkdir -p /home/pi/.soulforge/sessions && chown -R pi /home/pi/.soulforge
ENV SOULFORGE_TELEMETRY=0 DO_NOT_TRACK=1 SOULFORGE_NO_PROMPT=1
USER pi
WORKDIR /work
ENTRYPOINT ["pi"]
