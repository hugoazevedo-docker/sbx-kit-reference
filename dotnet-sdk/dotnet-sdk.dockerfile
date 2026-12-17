# syntax=docker/dockerfile:1
# Content recipe for dotnet-sdk.yaml: the .NET 10 SDK as one overlay.
#
# Everything is staged under /out in a build stage and shipped from `scratch`,
# so the overlay lands on any glibc base (it was verified on the Claude
# workload, dhi.io/sbx-templates:claude-code-docker). Nothing here writes under
# /home/agent: every path is /usr/share and /usr/local and owned by root.
FROM dhi.io/debian-base:trixie-dev AS build
ARG TARGETARCH
# Pin. It comes from the descriptor's arg (buildArg), so the download, the
# provide and the published tag cannot drift apart.
ARG DOTNET_SDK_VERSION

USER root
# jq reads Microsoft's release metadata. libssl3t64, libstdc++6 and zlib1g are
# what the SDK links against, here only so the build can *run* the dotnet it
# just unpacked and read the version back; the base the overlay lands on
# supplies its own (the Claude workload has all three).
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates jq libssl3t64 libstdc++6 zlib1g \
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

# ---- .NET SDK ----------------------------------------------------------------
# Microsoft publishes, per channel, a releases.json that lists every SDK with
# the URL and SHA-512 of each file. Both are taken from there, so the recipe
# never builds a URL by hand and a version Microsoft does not list fails here
# with a clear message. (The hash comes from the same publisher as the file, so
# it catches a corrupt or truncated transfer, not a compromised origin.)
# A release lists two SDK feature bands, in `sdk` and `sdks[]`; search both.
# Layout:
#   /usr/share/dotnet           the SDK plus the bundled runtimes. This is the
#                               default global install location on Linux, which
#                               is where an app's launcher looks when DOTNET_ROOT
#                               is unset.
#   /usr/local/bin/dotnet       link to the muxer; it resolves its own location
RUN set -eux; \
    case "${TARGETARCH}" in amd64) rid=linux-x64 ;; arm64) rid=linux-arm64 ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; esac; \
    channel="$(echo "${DOTNET_SDK_VERSION}" | cut -d. -f1-2)"; \
    curl -fsSL "https://builds.dotnet.microsoft.com/dotnet/release-metadata/${channel}/releases.json" -o /tmp/releases.json; \
    jq -r --arg v "${DOTNET_SDK_VERSION}" --arg rid "${rid}" ' \
        [ .releases[] | ([.sdk] + (.sdks // []))[] | select(.version == $v) \
          | .files[] | select(.rid == $rid and (.name | test("^dotnet-sdk-linux-.*[.]tar[.]gz$"))) ] \
        | first | "\(.url) \(.hash)"' /tmp/releases.json > /tmp/sdk.txt; \
    read -r url hash < /tmp/sdk.txt; \
    case "${url}" in https://builds.dotnet.microsoft.com/*) ;; \
      *) echo "SDK ${DOTNET_SDK_VERSION} (${rid}) is not in the ${channel} release metadata" >&2; exit 1 ;; esac; \
    test "${#hash}" -eq 128; \
    curl -fsSL "${url}" -o /tmp/dotnet-sdk.tar.gz; \
    echo "${hash}  /tmp/dotnet-sdk.tar.gz" | sha512sum -c -; \
    mkdir -p /out/usr/share/dotnet /out/usr/local/bin; \
    tar -xzf /tmp/dotnet-sdk.tar.gz -C /out/usr/share/dotnet --no-same-owner; \
    ln -s /usr/share/dotnet/dotnet /out/usr/local/bin/dotnet; \
    # The pin is a claim about content: make the build enforce it, from what
    # the SDK itself reports rather than from what was requested. Run the staged
    # copy under /out: the muxer resolves its own location, so it works there.
    # Invariant globalization is the same mode the ENV below sets for the
    # sandbox; this stage has no ICU either.
    HOME=/tmp DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 \
      /out/usr/share/dotnet/dotnet --version | grep -Fx "${DOTNET_SDK_VERSION}"; \
    # Every link must resolve inside the overlay.
    for l in /out/usr/local/bin/*; do \
      test -x "/out$(readlink "${l}")" || { echo "dangling link: ${l}" >&2; exit 1; }; \
    done

# Everything ships root-owned (extracted by root with --no-same-owner; vendor
# archives preserve the publisher's uid). Assert it instead of re-chowning,
# which would copy every file into a new layer. No /home entries are shipped,
# so the overlay can neither take nor hand away the agent's home.
RUN set -eu; \
    stray="$(find /out \( ! -uid 0 -o ! -gid 0 \) -print | head -n 5)"; \
    if [ -n "${stray}" ]; then echo "non-root-owned files in overlay:" >&2; echo "${stray}" >&2; exit 1; fi; \
    test ! -e /out/home

# The overlay: lands on any base.
FROM scratch
COPY --from=build /out /
# Static, tool-owned environment on the FINAL stage, so it reaches the agent
# process.
#  - DOTNET_SYSTEM_GLOBALIZATION_INVARIANT: the Claude base has no ICU, and
#    without this dotnet aborts at startup ("Couldn't find a valid ICU
#    package"). It is a setting of the whole sandbox rather than of one
#    launcher, because every program built and run here is a .NET program.
#  - DOTNET_CLI_TELEMETRY_OPTOUT / DOTNET_NOLOGO: no telemetry, and no banner an
#    agent would have to read past on every command.
ENV DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1
