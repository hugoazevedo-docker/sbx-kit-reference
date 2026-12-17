# syntax=docker/dockerfile:1
# Content recipe for devops-clis.yaml: gh, az, jf and pwsh as one overlay.
#
# Everything is staged under /out in a build stage and shipped from `scratch`,
# so the overlay lands on any base (it was verified on the Claude workload,
# dhi.io/sbx-templates:claude-code-docker). Nothing here writes under
# /home/agent: every path is /usr/local or /opt and owned by root.
FROM dhi.io/debian-base:trixie-dev AS build
ARG TARGETARCH
# Pins. The four tool versions come from the descriptor's args (buildArg), so
# the install, the provide and the published tag cannot drift apart.
ARG GH_VERSION
ARG AZ_VERSION
ARG JF_VERSION
ARG PWSH_VERSION
# Build-only details, not part of the kit's contract.
ARG UV_VERSION=0.13.15
# azure-cli is a Python application; it ships with its own CPython (below), so
# this is the interpreter az runs on whatever the base provides.
ARG AZ_PYTHON=3.12

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# A builder behind a TLS-intercepting proxy can supply its CA as the optional
# build-ca secret (`--secret id=build-ca,src=ca.pem`). It trusts the CA for
# this stage only; the final stage is `scratch`, so it never reaches the overlay.
RUN --mount=type=secret,id=build-ca \
    if [ -f /run/secrets/build-ca ]; then \
      mkdir -p /usr/local/share/ca-certificates \
   && cp /run/secrets/build-ca /usr/local/share/ca-certificates/build-ca.crt \
   && update-ca-certificates; \
    fi
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

RUN mkdir -p /out/usr/local/bin /out/opt

# ---- GitHub CLI --------------------------------------------------------------
# Release tarball, verified against the checksum file the release publishes.
RUN set -eux; \
    base="https://github.com/cli/cli/releases/download/v${GH_VERSION}"; \
    tgz="gh_${GH_VERSION}_linux_${TARGETARCH}.tar.gz"; \
    curl -fsSL "${base}/${tgz}" -o "/tmp/${tgz}"; \
    curl -fsSL "${base}/gh_${GH_VERSION}_checksums.txt" -o /tmp/gh.sums; \
    ( cd /tmp && grep "  ${tgz}\$" gh.sums | sha256sum -c - ); \
    mkdir /tmp/gh; \
    tar -xzf "/tmp/${tgz}" -C /tmp/gh --strip-components=1 --no-same-owner; \
    install -m 0755 /tmp/gh/bin/gh /out/usr/local/bin/gh; \
    # The pin is a claim about content: make the build enforce it.
    /out/usr/local/bin/gh --version | head -n1 | grep -F "gh version ${GH_VERSION} "

# ---- PowerShell --------------------------------------------------------------
# The tarball carries its own .NET runtime. The base has no ICU, so the launcher
# below sets .NET invariant-globalization mode: a wrapper rather than an ENV so
# the setting stays scoped to pwsh and does not leak into every other .NET
# program in the sandbox. Each variable can still be overridden by the caller.
RUN set -eux; \
    case "${TARGETARCH}" in amd64) pa=x64 ;; arm64) pa=arm64 ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; esac; \
    base="https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}"; \
    tgz="powershell-${PWSH_VERSION}-linux-${pa}.tar.gz"; \
    curl -fsSL "${base}/${tgz}" -o "/tmp/${tgz}"; \
    # hashes.sha256 is UTF-16 and marks files binary with a leading '*'.
    curl -fsSL "${base}/hashes.sha256" | iconv -f UTF-16 -t UTF-8 | tr -d '\r' \
      | sed 's/ \*/  /' > /tmp/pwsh.sums; \
    ( cd /tmp && grep "  ${tgz}\$" pwsh.sums | sha256sum -c - ); \
    mkdir -p /out/opt/microsoft/powershell/7; \
    tar -xzf "/tmp/${tgz}" -C /out/opt/microsoft/powershell/7 --no-same-owner; \
    chmod 0755 /out/opt/microsoft/powershell/7/pwsh

COPY --chmod=0755 <<'EOF' /out/usr/local/bin/pwsh
#!/bin/sh
# Launcher for PowerShell. The sandbox base ships no ICU, so run .NET in
# invariant-globalization mode; also keep telemetry and update checks off.
export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT="${DOTNET_SYSTEM_GLOBALIZATION_INVARIANT:-1}"
export POWERSHELL_TELEMETRY_OPTOUT="${POWERSHELL_TELEMETRY_OPTOUT:-1}"
export POWERSHELL_UPDATECHECK="${POWERSHELL_UPDATECHECK:-Off}"
exec /opt/microsoft/powershell/7/pwsh "$@"
EOF

# Run the real binary, not the launcher: the launcher names the final path
# (/opt/...), which does not exist yet under the /out staging root. The
# launcher itself is exercised in the composition test (see README).
RUN set -eux; \
    DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 HOME=/tmp \
      /out/opt/microsoft/powershell/7/pwsh -NoLogo -NoProfile -NonInteractive \
      -Command '$PSVersionTable.PSVersion.ToString()' | grep -Fx "${PWSH_VERSION}"

# ---- Azure CLI ---------------------------------------------------------------
# azure-cli is a Python application with a large dependency tree, so it cannot
# travel as a single binary and apt cannot travel in an overlay. Instead: a
# virtualenv whose interpreter travels with it. uv's *managed* CPython is
# downloaded into /opt/azure-cli/python, so venv/bin/python resolves inside the
# tree this overlay ships and the composed base needs no Python at all.
# Both directories are built at their final path (/opt/azure-cli) because a
# venv's launcher scripts carry an absolute shebang.
RUN set -eux; \
    case "${TARGETARCH}" in amd64) ua=x86_64 ;; arm64) ua=aarch64 ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; esac; \
    base="https://github.com/astral-sh/uv/releases/download/${UV_VERSION}"; \
    f="uv-${ua}-unknown-linux-gnu.tar.gz"; \
    curl -fsSL "${base}/${f}" -o "/tmp/${f}"; \
    curl -fsSL "${base}/${f}.sha256" -o "/tmp/${f}.sha256"; \
    ( cd /tmp && sha256sum -c "${f}.sha256" ); \
    mkdir -p /usr/local/bin; \
    tar -xzf "/tmp/${f}" -C /usr/local/bin --strip-components=1 --no-same-owner "uv-${ua}-unknown-linux-gnu/uv"

ENV UV_PYTHON_INSTALL_DIR=/opt/azure-cli/python \
    UV_LINK_MODE=copy \
    UV_COMPILE_BYTECODE=1 \
    UV_NO_CACHE=1
RUN set -eux; \
    uv venv --managed-python --python "${AZ_PYTHON}" /opt/azure-cli/venv; \
    uv pip install --python /opt/azure-cli/venv/bin/python "azure-cli==${AZ_VERSION}"; \
    # The interpreter must live inside the tree that ships, or the overlay
    # breaks on any base whose python differs from this one.
    case "$(readlink -f /opt/azure-cli/venv/bin/python)" in \
      /opt/azure-cli/python/*) ;; \
      *) echo "venv interpreter is not self-contained" >&2; exit 1 ;; esac; \
    ln -s /opt/azure-cli/venv/bin/az /out/usr/local/bin/az; \
    # And the pin: the version the CLI itself reports, not the one requested.
    AZURE_CONFIG_DIR=/tmp/azcfg AZURE_CORE_COLLECT_TELEMETRY=false \
      /out/usr/local/bin/az version --query '"azure-cli"' -o tsv | grep -Fx "${AZ_VERSION}"; \
    cp -a /opt/azure-cli /out/opt/azure-cli

# ---- JFrog CLI ---------------------------------------------------------------
# JFrog publishes the binary from its own Artifactory. Artifactory reports the
# stored SHA-256 in the X-Checksum-Sha256 response header; the build requires
# it and checks the download against it (this catches a corrupt or truncated
# transfer, not a compromised host, because both come from the same origin).
RUN set -eux; \
    url="https://releases.jfrog.io/artifactory/jfrog-cli/v2-jf/${JF_VERSION}/jfrog-cli-linux-${TARGETARCH}/jf"; \
    curl -fsSL "${url}" -o /tmp/jf; \
    expected="$(curl -fsSI "${url}" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-checksum-sha256"{print $2}')"; \
    test -n "${expected}" || { echo "releases.jfrog.io returned no X-Checksum-Sha256" >&2; exit 1; }; \
    echo "${expected}  /tmp/jf" | sha256sum -c -; \
    install -m 0755 /tmp/jf /out/usr/local/bin/jf; \
    HOME=/tmp JFROG_CLI_AVOID_NEW_VERSION_WARNING=true /out/usr/local/bin/jf --version \
      | grep -F "jf version ${JF_VERSION}"

# Everything ships root-owned. Vendor tarballs preserve the publisher's uid, and
# on an unknown base that id may be a real account, so every archive above is
# extracted with --no-same-owner by root. Assert it instead of re-chowning: a
# recursive chown copies every file up into a new layer and roughly doubles it.
# No /home entries are shipped, so the overlay can neither take nor hand away
# the agent's home.
RUN set -eu; \
    stray="$(find /out \( ! -uid 0 -o ! -gid 0 \) -print | head -n 5)"; \
    if [ -n "${stray}" ]; then echo "non-root-owned files in overlay:" >&2; echo "${stray}" >&2; exit 1; fi; \
    test ! -e /out/home

# The overlay: lands on any base.
FROM scratch
COPY --from=build /out /
# Static, tool-owned environment on the FINAL stage, so it reaches the agent
# process. (PowerShell's variables live in its launcher instead; see above.)
#  - az: no telemetry, and no interactive subscription picker after `az login`
#    (an agent has no one to answer it).
#  - jf: skip the "new version available" check against releases.jfrog.io, a
#    host the runtime policy does not grant.
ENV AZURE_CORE_COLLECT_TELEMETRY=false \
    AZURE_CORE_LOGIN_EXPERIENCE_V2=off \
    JFROG_CLI_AVOID_NEW_VERSION_WARNING=true
