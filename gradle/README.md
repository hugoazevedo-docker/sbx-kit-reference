# gradle

A v3 **mixin** that adds **Gradle** to the Claude workload, built to sit beside
[`devops-clis`](../devops-clis) and [`java-jdk`](../java-jdk). It needs a JDK in
the same composition and says so: `requires: ["jdk >= 17"]` (Gradle 9 needs
Java 17 or later to run), which the `java-jdk` kit satisfies.

| | |
|---|---|
| Tool | Gradle |
| Default version | `9.9.4` |
| Source | binary distribution from `services.gradle.org`, checked against its published `.sha256` |
| Installed in | `/opt/gradle` (root-owned) |
| On `PATH` | `gradle` (link in `/usr/local/bin`) |
| Environment | `GRADLE_HOME=/opt/gradle` (`JAVA_HOME` is the JDK kit's) |
| Provides | `gradle@<version>` |
| Requires | `jdk >= 17` |
| Size | 135 MB compressed |

Nothing is written under `/home/agent`.

## Use

```sh
sbx run <claude-workload> --kit ./devops-clis --kit ./java-jdk --kit ./gradle .
sbx kit inspect ./gradle
```

Composing it **without** a JDK kit is refused at resolution with
`gradle requires "jdk >= 17" but nothing in the set provides it`.

Inside the sandbox:

```sh
gradle --console=plain build
./gradlew --console=plain build      # a project's own wrapper works too
```

## Args

| Arg | Phase | Default | Purpose |
|---|---|---|---|
| `gradleVersion` | build | `9.9.4` | Gradle release, `x.y` or `x.y.z` |
| `context_delivery` | create | `progressive` | How the agent reads this kit's guidance |

Override with, for example, `--kit-arg gradle.gradleVersion=9.9.3`. The version
drives the download, the build's version check (it runs the unpacked `gradle` and
reads `Gradle <version>` back), the `provides` entry and the published tag. Gradle
9 needs Java 17+; an older Gradle line is accepted by the pattern but the
`jdk >= 17` requirement is the 9.x one.

## Network access the kit declares

The sandbox is deny-by-default. These hosts were found by following the real
redirects, not guessed:

| Purpose | Hosts |
|---|---|
| Maven Central (`mavenCentral()`) | `repo.maven.apache.org` |
| Gradle plugin portal (artifacts answer `303` to a second host) | `plugins.gradle.org`, `plugins-artifacts.gradle.org` |
| Wrapper distribution download: `services.gradle.org` answers `307` to a GitHub release asset, which answers `302` to the CDN | `services.gradle.org`, `github.com`, `release-assets.githubusercontent.com` |

`github.com` is allowed as a whole host because of that redirect;
[`devops-clis`](../devops-clis) allows it for `gh` as well.

**Not allowed**, so these fail with HTTP 403 until you allow them:

| You want | Allow |
|---|---|
| JDK toolchain auto-provisioning | `api.foojay.io` and the download host it names |
| Build scans | `scans.gradle.com` |
| A company repository (Artifactory, GitHub Packages) | its host |

A refused request returns `Approval required for <host>` or
`Blocked by network policy`. Allow it from your **host** terminal
(`<sandbox-name>` is what `sbx ls` shows):

```sh
sbx policy allow network --sandbox <sandbox-name> <host>
sbx policy log <sandbox-name>
```

## Things to know

- **The wrapper needs the JDK kit's CA hook.** `./gradlew` downloads its Gradle
  through `github.com`, which the sandbox proxy re-signs. Java only trusts its own
  keystore, and the `java-jdk` kit imports the sandbox's CA into it at boot.
  Measured on the Claude base: `gradle wrapper --gradle-version 8.14.3` failed
  without that hook and `./gradlew --version` then downloaded and ran Gradle
  8.14.3 with it. Another provider of `jdk` would need to do the same.
- **Builds use the installed JDK.** `java { toolchain { languageVersion = 25 } }`
  works. A build asking for a different toolchain needs `api.foojay.io` and fails
  to find it otherwise.
- **`~/.gradle` holds the dependency cache, wrapper distributions and daemon.** It
  lives in the agent's home, so it is empty after the sandbox is re-created and
  survives stop/start.
- **The Gradle tree is root-owned.** Configure with `~/.gradle/gradle.properties`
  and the project's own files, not `/opt/gradle`.
- The kit does not compose with another kit that provides `gradle`.
- The recipe needs the Debian JRE only in the build stage, to run
  `gradle --version`; the overlay ships no JVM.

## Building and verifying

```sh
cd gradle

docker buildx build . -f gradle.yaml --output type=cacheonly
docker buildx build . -f gradle.yaml -t gradle:9.9.4 \
  --output type=oci,dest=/tmp/gradle-layout,tar=false
kit-tck validate --layout /tmp/gradle-layout 9.9.4
```

A builder behind a TLS-intercepting proxy can supply its CA with
`--secret id=build-ca,src=ca.pem`.

What was checked: `kit-tck` 20/20; composed with `java-jdk` onto
`dhi.io/sbx-templates:claude-code-docker` and run as `agent`: `gradle --version`
reports Gradle 9.9.4 on Java 25.0.5.1; a real `gradle build` with a
plugin-portal plugin and a Maven Central dependency succeeded through the sandbox
proxy and `gradle run` printed its output; and the wrapper download described
above.
