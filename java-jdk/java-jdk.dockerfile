# syntax=docker/dockerfile:1
# Content recipe for java-jdk.yaml: Eclipse Temurin JDK 25 as one overlay.
#
# Everything is staged under /out in a build stage and shipped from `scratch`,
# so the overlay lands on any glibc base (it was verified on the Claude
# workload, dhi.io/sbx-templates:claude-code-docker). Nothing here writes under
# /home/agent: every path is /opt or /usr/local and owned by root.
FROM dhi.io/debian-base:trixie-dev AS build
ARG TARGETARCH
# Pins. Both come from the descriptor's args (buildArg), so the download, the
# provide and the published tag cannot drift apart.
ARG JDK_VERSION
ARG JDK_BUILD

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

# ---- Temurin JDK -------------------------------------------------------------
# The release tarball from Adoptium's GitHub releases, verified against the
# .sha256.txt the release publishes beside it (that catches a corrupt or
# truncated transfer; both files come from the same origin). Layout:
#   /opt/java/openjdk            the JDK, relocatable
#   /usr/local/bin/<tool>        one link per bin/ entry, so every JDK tool is
#                                on PATH without touching PATH
# The names embed the version and build (jdk-25.0.5.1+2 / ..._25.0.5.1_2); a
# mismatched pair 404s here rather than installing something else.
RUN set -eux; \
    case "${TARGETARCH}" in amd64) ja=x64 ;; arm64) ja=aarch64 ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; esac; \
    base="https://github.com/adoptium/temurin25-binaries/releases/download/jdk-${JDK_VERSION}%2B${JDK_BUILD}"; \
    tgz="OpenJDK25U-jdk_${ja}_linux_hotspot_${JDK_VERSION}_${JDK_BUILD}.tar.gz"; \
    curl -fsSL "${base}/${tgz}" -o "/tmp/${tgz}"; \
    curl -fsSL "${base}/${tgz}.sha256.txt" -o /tmp/jdk.sha256; \
    ( cd /tmp && sha256sum -c jdk.sha256 ); \
    mkdir -p /out/opt/java/openjdk /out/usr/local/bin; \
    tar -xzf "/tmp/${tgz}" -C /out/opt/java/openjdk --strip-components=1 --no-same-owner; \
    for b in /out/opt/java/openjdk/bin/*; do \
      ln -s "/opt/java/openjdk/bin/$(basename "${b}")" "/out/usr/local/bin/$(basename "${b}")"; \
    done; \
    # The pin is a claim about content: make the build enforce it, from what
    # the binaries themselves report rather than from what was requested.
    java=/out/opt/java/openjdk/bin; \
    "${java}/java" -XshowSettings:properties -version 2>&1 \
      | grep -E "^ +java\.runtime\.version = ${JDK_VERSION}\+${JDK_BUILD}(-|$)"; \
    "${java}/javac" -version 2>&1 | grep -Fx "javac ${JDK_VERSION}"; \
    # Every link must resolve inside the overlay: a link to a name the JDK does
    # not ship would be dangling on any base.
    for l in /out/usr/local/bin/*; do \
      test -x "/out$(readlink "${l}")" || { echo "dangling link: ${l}" >&2; exit 1; }; \
    done

# Everything ships root-owned. The tarball is extracted by root with
# --no-same-owner because vendor archives preserve the publisher's uid, and on
# an unknown base that id may be a real account. Assert it instead of
# re-chowning, which would copy every file into a new layer. No /home entries
# are shipped, so the overlay can neither take nor hand away the agent's home.
RUN set -eu; \
    stray="$(find /out \( ! -uid 0 -o ! -gid 0 \) -print | head -n 5)"; \
    if [ -n "${stray}" ]; then echo "non-root-owned files in overlay:" >&2; echo "${stray}" >&2; exit 1; fi; \
    test ! -e /out/home

# The overlay: lands on any base.
FROM scratch
COPY --from=build /out /
# Static, tool-owned environment on the FINAL stage, so it reaches the agent
# process. JAVA_HOME is what Maven, Gradle and IDE tooling look for first.
ENV JAVA_HOME=/opt/java/openjdk
