# java-jdk

A v3 **mixin** that adds **Eclipse Temurin JDK 25** (LTS) to the Claude workload,
built to sit beside [`devops-clis`](../devops-clis), [`maven`](../maven) and
[`gradle`](../gradle). The Maven and Gradle kits require a JDK, and this one
provides it.

| | |
|---|---|
| Distribution | Eclipse Temurin (Adoptium), GitHub release tarball, checksum-verified |
| Default version | `25.0.5.1` (build `+2`) |
| Installed in | `/opt/java/openjdk` (root-owned) |
| On `PATH` | every `bin/` tool, linked into `/usr/local/bin`: `java` `javac` `jar` `jshell` `jlink` `jpackage` `jcmd` `jfr` `jdb` `jdeps` `javadoc` `javap` `keytool` and the rest |
| Environment | `JAVA_HOME=/opt/java/openjdk` |
| Provides | `java@<version>` and `jdk@<version>` |
| Size | 142 MB compressed |

Nothing is written under `/home/agent`. The kit declares no `requires` (the JDK is
self-contained) and **no network access**: the JDK itself talks to nothing. The
hosts a Java build needs belong to the `maven` and `gradle` kits.

## Use

```sh
sbx run <claude-workload> --kit ./devops-clis --kit ./java-jdk .
sbx kit inspect ./java-jdk        # resolved declarations
```

Inside the sandbox:

```sh
java --version
java Hello.java          # run a single source file
```

## Args

| Arg | Phase | Default | Purpose |
|---|---|---|---|
| `jdkVersion` | build | `25.0.5.1` | Temurin 25 release, without the build number. Must match `25`, `25.x.y` or `25.x.y.z`. |
| `jdkBuild` | build | `2` | The build number, the part after `+` in the release tag (`jdk-25.0.5.1+2`). Change it together with `jdkVersion`. |
| `context_delivery` | create | `progressive` | How the agent reads this kit's guidance |

To pin a different release, change both, for example the `25.0.5+8` release:
`--kit-arg java-jdk.jdkVersion=25.0.5 --kit-arg java-jdk.jdkBuild=8`. A mismatched
pair fails the download with a 404 rather than installing something else. Build
args apply when the kit is built from a local directory (as here); a published
kit has them fixed by its tag.

`jdkVersion` drives the download, the build's version check, the `provides`
entries and the published tag, so a provide cannot claim a version the overlay
does not carry. The build re-reads the version from the installed `java` and
`javac` and fails on a mismatch.

## Trusting the sandbox's CA (the startup hook)

The sandbox proxy re-signs TLS for the hosts where it injects credentials
(`github.com`, and any host a credential kit binds) and adds its CA to the
**system** trust store at boot. Java does not read the system store: it trusts
`lib/security/cacerts` inside the JDK, which has never heard of that CA.

Measured on the Claude base: a Java HTTPS request to `github.com` fails with
`PKIX path building failed` without the hook and returns `200` with it, while
hosts the proxy only tunnels (Maven Central, for one) work either way. It
matters in practice because Gradle's wrapper download redirects to `github.com`
and because Maven or Gradle against a JFrog Artifactory goes through an injected
host.

So the kit has one startup hook, run as root on every boot, that imports each
`/usr/local/share/ca-certificates/*.crt` into the JDK's own keystore
(`keytool -cacerts`). It leaves the JDK's public roots alone, deletes before it
imports so it is idempotent and a rotated CA replaces the old one, reports a
failure without stopping the boot, and does nothing on a base without that
directory. The base's own `/etc/ssl/certs/java/cacerts` could not be linked in
instead: it is empty on the Claude base.

If a Java tool still fails with `PKIX path building failed`, check that the CA is
in the keystore:

```sh
keytool -cacerts -storepass changeit -list | grep -i sandbox-ca
```

Do not disable certificate checking to work around it.

## Things to know

- **The base already carries Debian's JDK 21** under `/usr/lib/jvm`, but with no
  `java` on `PATH`. It is untouched and not used; `JAVA_HOME` and `PATH` point at
  this JDK.
- **`JAVA_TOOL_OPTIONS`.** The sandbox sets it to give the JVM its proxy settings,
  so every `java` run prints `Picked up JAVA_TOOL_OPTIONS: ...` on stderr. That
  is expected. The kit does not set or change it.
- **The JDK tree is root-owned.** Other JDKs or toolchains go under the agent's
  home, not into `/opt/java`.
- **Not covered:** JDK 21 and other lines, and non-Temurin vendors. This kit is
  one JDK, pinned.
- The kit does not compose with another kit that provides `java` or `jdk` (one
  name has one provider per composition).

## Building and verifying

```sh
cd java-jdk

# 1. validate + build (the descriptor is checked first)
docker buildx build . -f java-jdk.yaml --output type=cacheonly

# 2. export a layout and judge it
docker buildx build . -f java-jdk.yaml -t java-jdk:25.0.5.1 \
  --output type=oci,dest=/tmp/java-jdk-layout,tar=false
kit-tck validate --layout /tmp/java-jdk-layout 25.0.5.1
```

A builder behind a TLS-intercepting proxy can supply its CA with
`--secret id=build-ca,src=ca.pem`; it is trusted for the build stage only and
never reaches the overlay.

What was checked: `kit-tck` 20/20; every layer entry owned by `0/0`; the overlay
composed onto `dhi.io/sbx-templates:claude-code-docker` and run as `agent`
(`java`, `javac`, `jshell`, `keytool`, `java Hello.java`); the CA hook run twice
for idempotence; HTTPS to `github.com` with and without the hook.
