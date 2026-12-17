# dotnet-sdk

A v3 **mixin** that adds the **.NET 10 SDK** to the Claude workload, built to sit
beside [`devops-clis`](../devops-clis). The SDK tarball bundles the .NET and
ASP.NET Core runtimes, so apps build and run with nothing else installed.

| | |
|---|---|
| Tool | .NET SDK (10.0 channel) |
| Default version | `10.0.405` (bundles runtime `10.0.16`) |
| Source | Microsoft's tarball, URL and SHA-512 taken from the channel's `releases.json` |
| Installed in | `/usr/share/dotnet` (root-owned), the default global install location on Linux |
| On `PATH` | `dotnet` (link in `/usr/local/bin`) |
| Environment | `DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1`, `DOTNET_CLI_TELEMETRY_OPTOUT=1`, `DOTNET_NOLOGO=1` |
| Provides | `dotnet@<version>` |
| Size | 234 MB compressed |

Nothing is written under `/home/agent`. The kit declares no `requires`: the SDK
carries its own runtime and needs only what the Claude base already has (libc,
libstdc++, zlib, OpenSSL).

## Use

```sh
sbx run <claude-workload> --kit ./devops-clis --kit ./dotnet-sdk .
sbx kit inspect ./dotnet-sdk
```

Inside the sandbox:

```sh
dotnet new console -o app && cd app
dotnet run
dotnet test
dotnet publish -c Release
```

## Args

| Arg | Phase | Default | Purpose |
|---|---|---|---|
| `dotnetSdkVersion` | build | `10.0.405` | SDK version (`10.0.x`). This is the **SDK's** number, not the runtime's `10.0.16`. |
| `context_delivery` | create | `progressive` | How the agent reads this kit's guidance |

Override with, for example, `--kit-arg dotnet-sdk.dotnetSdkVersion=10.0.116`. The
version must be listed in Microsoft's
`https://builds.dotnet.microsoft.com/dotnet/release-metadata/10.0/releases.json`;
anything else fails the build with `SDK <version> (<rid>) is not in the 10.0
release metadata`. It drives the download, the build's version check (it runs the
unpacked `dotnet --version`), the `provides` entry and the published tag.

## Network access the kit declares

The sandbox is deny-by-default. The runtime policy allows exactly:

| Purpose | Host |
|---|---|
| NuGet restore, `dotnet add package`, `dotnet tool install` | `api.nuget.org` |

Checked with a real `dotnet add package Newtonsoft.Json` and `dotnet run`:
`api.nuget.org` alone was enough, no CDN host was needed.

**Not allowed**, so these fail with HTTP 403 until you allow them:

| You want | Allow |
|---|---|
| `dotnet workload install`, `dotnet-install` scripts | `builds.dotnet.microsoft.com` |
| A company NuGet feed (Artifactory, Azure Artifacts) | its host |

A refused request returns `Approval required for <host>` or
`Blocked by network policy`. Allow it from your **host** terminal
(`<sandbox-name>` is what `sbx ls` shows):

```sh
sbx policy allow network --sandbox <sandbox-name> <host>
sbx policy log <sandbox-name>
```

## Things to know

- **Invariant globalization is on, and has to be.** The Claude base has no ICU
  libraries. Measured: with the variable unset, `dotnet --version` aborts with
  `Couldn't find a valid ICU package installed on the system`. The cost is that
  culture-specific formatting, comparison and casing behave as the invariant
  culture. It is set for the whole sandbox, not a launcher, because every program
  built and run here is a .NET program. (`pwsh` from `devops-clis` sets the same
  mode in its own launcher with a default, so the two agree.)
- **No time-zone database.** The base has no `tzdata`, so
  `TimeZoneInfo.FindSystemTimeZoneById("America/New_York")` throws
  `TimeZoneNotFoundException`. UTC and `DateTimeOffset` work. An overlay cannot
  fix this without shipping files the base owns.
- **App hosts work without `DOTNET_ROOT`.** A published app's native launcher
  found `/usr/share/dotnet` by default.
- **The SDK tree is root-owned**, so `dotnet workload install` cannot write into
  it. `dotnet tool install -g` works and puts tools in `~/.dotnet/tools`.
- **`~/.nuget/packages` is the package cache.** It lives in the agent's home, so
  it is empty after the sandbox is re-created and survives stop/start.
- The kit does not compose with another kit that provides `dotnet`.

## Building and verifying

```sh
cd dotnet-sdk

docker buildx build . -f dotnet-sdk.yaml --output type=cacheonly
docker buildx build . -f dotnet-sdk.yaml -t dotnet-sdk:10.0.405 \
  --output type=oci,dest=/tmp/dotnet-sdk-layout,tar=false
kit-tck validate --layout /tmp/dotnet-sdk-layout 10.0.405
```

A builder behind a TLS-intercepting proxy can supply its CA with
`--secret id=build-ca,src=ca.pem`.

What was checked: `kit-tck` 20/20; every layer entry owned by `0/0`; composed onto
`dhi.io/sbx-templates:claude-code-docker` and run as `agent`: `dotnet --version`,
`--list-sdks` and `--list-runtimes`, `dotnet new`, `build`, `run` and `publish`,
the published app's native launcher with `DOTNET_ROOT` unset, a NuGet package
restore through the sandbox proxy, and `dotnet tool install -g` (installed and
ran `dotnetsay`).
