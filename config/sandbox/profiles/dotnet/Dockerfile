# Sandbox image for .NET repositories (profile "dotnet"): the .NET SDKs, pi, and what the code
# navigation tools need (Python, ripgrep). No network but the model server (pi-llama-proxy) and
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

RUN useradd -m pi && git config --system --add safe.directory /work \
 && mkdir -p /work && chown pi /work
USER pi
WORKDIR /work
ENTRYPOINT ["pi"]
