# syntax=docker/dockerfile:1
# Content recipe for maven.yaml: Apache Maven as one overlay.
#
# Everything is staged under /out in a build stage and shipped from `scratch`,
# so the overlay lands on any base (it was verified on the Claude workload,
# dhi.io/sbx-templates:claude-code-docker). Nothing here writes under
# /home/agent: every path is /opt or /usr/local and owned by root.
FROM dhi.io/debian-base:trixie-dev AS build
ARG TARGETARCH
# Pin. It comes from the descriptor's arg (buildArg), so the download, the
# provide and the published tag cannot drift apart.
ARG MAVEN_VERSION

USER root
# default-jre-headless is here only so the build can *run* the mvn it just
# unpacked and read the version back. It stays in this stage; the overlay ships
# no JVM (the java-jdk kit supplies the one the composed sandbox runs on).
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates default-jre-headless \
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

# ---- Apache Maven ------------------------------------------------------------
# The binary distribution is published on Maven Central beside the artifact's
# POM, with a .sha512 file holding the bare digest. Checking the download
# against it catches a corrupt or truncated transfer (not a compromised host,
# because both come from the same origin). Layout:
#   /opt/maven               the distribution (bin/, boot/, conf/, lib/)
#   /usr/local/bin/mvn       links to its launchers; bin/mvn resolves its own
#   /usr/local/bin/mvnDebug  symlink to find MAVEN_HOME
RUN set -eux; \
    base="https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/${MAVEN_VERSION}"; \
    tgz="apache-maven-${MAVEN_VERSION}-bin.tar.gz"; \
    curl -fsSL "${base}/${tgz}" -o "/tmp/${tgz}"; \
    sum="$(curl -fsSL "${base}/${tgz}.sha512" | tr -d ' \r\n')"; \
    test "${#sum}" -eq 128; \
    echo "${sum}  /tmp/${tgz}" | sha512sum -c -; \
    mkdir -p /out/opt/maven /out/usr/local/bin; \
    tar -xzf "/tmp/${tgz}" -C /out/opt/maven --strip-components=1 --no-same-owner; \
    ln -s /opt/maven/bin/mvn      /out/usr/local/bin/mvn; \
    ln -s /opt/maven/bin/mvnDebug /out/usr/local/bin/mvnDebug; \
    # The pin is a claim about content: make the build enforce it, from what
    # the launcher reports rather than from what was requested. Run the staged
    # copy under /out: bin/mvn resolves its own home, so it works there.
    HOME=/tmp /out/opt/maven/bin/mvn -v | head -n1 | grep -F "Apache Maven ${MAVEN_VERSION} "; \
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
# process. MAVEN_HOME is what IDE tooling and some plugins look for. JAVA_HOME
# is deliberately not set here: the JDK kit owns it.
ENV MAVEN_HOME=/opt/maven
