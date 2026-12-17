# maven

A v3 **mixin** that adds **Apache Maven** to the Claude workload, built to sit
beside [`devops-clis`](../devops-clis) and [`java-jdk`](../java-jdk). It needs a
JDK in the same composition and says so: `requires: ["jdk >= 8"]`, which the
`java-jdk` kit satisfies.

| | |
|---|---|
| Tool | Apache Maven (3.x line) |
| Default version | `3.9.16` |
| Source | binary tarball from Maven Central, checked against its published `.sha512` |
| Installed in | `/opt/maven` (root-owned) |
| On `PATH` | `mvn`, `mvnDebug` (links in `/usr/local/bin`) |
| Environment | `MAVEN_HOME=/opt/maven` (`JAVA_HOME` is the JDK kit's) |
| Provides | `maven@<version>` |
| Requires | `jdk >= 8` |
| Size | 9 MB compressed |

Nothing is written under `/home/agent`.

## Use

```sh
sbx run <claude-workload> --kit ./devops-clis --kit ./java-jdk --kit ./maven .
sbx kit inspect ./maven
```

Composing it **without** a JDK kit is refused at resolution with
`maven requires "jdk >= 8" but nothing in the set provides it`, rather than
shipping a `mvn` that fails on first use.

Inside the sandbox:

```sh
mvn -B -ntp package      # batch mode, no per-file download progress
```

## Args

| Arg | Phase | Default | Purpose |
|---|---|---|---|
| `mavenVersion` | build | `3.9.16` | Maven 3.x release. Must match `3.x.y`. |
| `context_delivery` | create | `progressive` | How the agent reads this kit's guidance |

Maven 4 is refused by the pattern on purpose: it needs Java 17 or later, which
`jdk >= 8` does not express. Override with, for example,
`--kit-arg maven.mavenVersion=3.9.15`. The version drives the download, the
build's version check (it runs the unpacked `mvn` and reads the version back),
the `provides` entry and the published tag.

## Network access the kit declares

The sandbox is deny-by-default. The runtime policy allows exactly:

| Purpose | Host |
|---|---|
| Maven Central (the default repository) | `repo.maven.apache.org` |

A project that declares another repository (a company Artifactory, GitHub
Packages, a Spring milestone repo) fails to resolve from it with HTTP 403 and an
`Approval required for <host>` or `Blocked by network policy` body. That is the
sandbox firewall. Allow the host from your **host** terminal (`<sandbox-name>` is
what `sbx ls` shows):

```sh
sbx policy allow network --sandbox <sandbox-name> <host>
sbx policy log <sandbox-name>          # what was refused
```

If your repositories live on the JFrog instance `devops-clis` targets,
`infradock.jfrog.io` is already allowed by that kit. Pointing Maven at it is a
`~/.m2/settings.xml` mirror, which this kit does not write because the repository
path and credentials are yours.

## Things to know

- **`~/.m2/repository` is the local repository.** It lives in the agent's home,
  so it is empty after the sandbox is re-created and survives stop/start.
- **TLS to Artifactory and GitHub** works because the `java-jdk` kit's startup
  hook imports the sandbox's CA into the JDK. Another provider of `jdk` would
  need to do the same.
- **The Maven tree is root-owned.** Configure through `~/.m2/settings.xml` and
  the project's `.mvn/`, not `/opt/maven/conf`.
- The Maven Wrapper (`./mvnw`) works: it downloads Maven from Maven Central.
- The kit does not compose with another kit that provides `maven`.
- The recipe needs the Debian JRE only in the build stage, to run `mvn -v`; the
  overlay ships no JVM.

## Building and verifying

```sh
cd maven

docker buildx build . -f maven.yaml --output type=cacheonly
docker buildx build . -f maven.yaml -t maven:3.9.16 \
  --output type=oci,dest=/tmp/maven-layout,tar=false
kit-tck validate --layout /tmp/maven-layout 3.9.16
```

A builder behind a TLS-intercepting proxy can supply its CA with
`--secret id=build-ca,src=ca.pem`.

What was checked: `kit-tck` 20/20; composed with `java-jdk` onto
`dhi.io/sbx-templates:claude-code-docker` and run as `agent`: `mvn -v` reports
Maven 3.9.16 on Java 25.0.5.1, and a real `mvn -B -ntp package` resolved
`commons-lang3` from Maven Central through the sandbox proxy and built a jar; the
Maven Wrapper (`mvn wrapper:wrapper`, then `./mvnw -v`) downloaded its own Maven
3.9.16 from Maven Central. The version override (`3.9.15`) installs that version;
`4.0.0` is rejected by the pattern.
