# syntax=docker/dockerfile:1
# Content recipe for gradle.yaml: Gradle as one overlay.
#
# Everything is staged under /out in a build stage and shipped from `scratch`,
# so the overlay lands on any base (it was verified on the Claude workload,
# dhi.io/sbx-templates:claude-code-docker). Nothing here writes under
# /home/agent: every path is /opt or /usr/local and owned by root.
FROM dhi.io/debian-base:trixie-dev AS build
ARG TARGETARCH
# Pin. It comes from the descriptor's arg (buildArg), so the download, the
# provide and the published tag cannot drift apart.
ARG GRADLE_VERSION

USER root
# default-jre-headless is here only so the build can *run* the gradle it just
# unpacked and read the version back. It stays in this stage; the overlay ships
# no JVM (the java-jdk kit supplies the one the composed sandbox runs on).
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates unzip default-jre-headless \
 && rm -rf /var/lib/apt/lists/*

# A builder behind a TLS-intercepting proxy can supply its CA as the optional
# build-ca secret (`--secret id=build-ca,src=ca.pem`). It trusts the CA for
# this stage only; the final stage is `scratch`, so it never reaches the overlay.
# (update-ca-certificates also refreshes the JRE's keystore above.)
RUN --mount=type=secret,id=build-ca \
    if [ -f /run/secrets/build-ca ]; then \
      mkdir -p /usr/local/share/ca-certificates \
   && cp /run/secrets/build-ca /usr/local/share/ca-certificates/build-ca.crt \
   && update-ca-certificates; \
    fi
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

# ---- Gradle ------------------------------------------------------------------
# The binary distribution from services.gradle.org (a redirector: the zip comes
# from a GitHub release asset, the checksum from downloads.gradle.org), checked
# against the .sha256 file Gradle publishes beside it. That catches a corrupt or
# truncated transfer, not a compromised host, because both come from the same
# publisher. Layout:
#   /opt/gradle              the distribution (bin/, lib/, init.d/)
#   /usr/local/bin/gradle    link to its launcher; bin/gradle resolves its own
#                            symlink to find GRADLE_HOME
RUN set -eux; \
    base="https://services.gradle.org/distributions"; \
    zip="gradle-${GRADLE_VERSION}-bin.zip"; \
    curl -fsSL "${base}/${zip}" -o "/tmp/${zip}"; \
    sum="$(curl -fsSL "${base}/${zip}.sha256" | tr -d ' \r\n')"; \
    test "${#sum}" -eq 64; \
    echo "${sum}  /tmp/${zip}" | sha256sum -c -; \
    mkdir -p /out/opt /out/usr/local/bin /tmp/gradle-unzip; \
    unzip -q "/tmp/${zip}" -d /tmp/gradle-unzip; \
    mv "/tmp/gradle-unzip/gradle-${GRADLE_VERSION}" /out/opt/gradle; \
    test -x /out/opt/gradle/bin/gradle; \
    ln -s /opt/gradle/bin/gradle /out/usr/local/bin/gradle; \
    # The pin is a claim about content: make the build enforce it, from what
    # the launcher reports rather than from what was requested. Run the staged
    # copy under /out: bin/gradle resolves its own home, so it works there.
    GRADLE_USER_HOME=/tmp/gradle-home /out/opt/gradle/bin/gradle --version --no-daemon \
      | grep -Fx "Gradle ${GRADLE_VERSION}"; \
    # Every link must resolve inside the overlay.
    for l in /out/usr/local/bin/*; do \
      test -x "/out$(readlink "${l}")" || { echo "dangling link: ${l}" >&2; exit 1; }; \
    done

# Everything ships root-owned (unzipped by root, which does not carry the
# archive's owners; vendor archives otherwise preserve the publisher's uid).
# Assert it instead of re-chowning, which would copy every file into a new
# layer. No /home entries are shipped, so the overlay can neither take nor hand
# away the agent's home.
RUN set -eu; \
    stray="$(find /out \( ! -uid 0 -o ! -gid 0 \) -print | head -n 5)"; \
    if [ -n "${stray}" ]; then echo "non-root-owned files in overlay:" >&2; echo "${stray}" >&2; exit 1; fi; \
    test ! -e /out/home

# The overlay: lands on any base.
FROM scratch
COPY --from=build /out /
# Static, tool-owned environment on the FINAL stage, so it reaches the agent
# process. GRADLE_HOME is what IDE tooling looks for. JAVA_HOME is deliberately
# not set here: the JDK kit owns it.
ENV GRADLE_HOME=/opt/gradle
