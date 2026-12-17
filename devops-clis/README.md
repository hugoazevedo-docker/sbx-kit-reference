# devops-clis

A v3 **mixin** that adds four CLIs to the Claude workload, wired to the JFrog
instance **https://infradock.jfrog.io**:

| Tool | Binary | Default version | Source |
|---|---|---|---|
| GitHub CLI | `gh` | 2.107.0 | GitHub release tarball, checksum-verified |
| Azure CLI | `az` | 2.94.1 | `azure-cli` from PyPI, in a venv with its own bundled CPython 3.12 |
| JFrog CLI | `jf` | 2.137.0 | `releases.jfrog.io`, checked against Artifactory's `X-Checksum-Sha256` |
| PowerShell | `pwsh` | 7.7.1 | GitHub release tarball, checksum-verified |

Everything lands in `/usr/local/bin` and `/opt`, root-owned. Nothing is written
under `/home/agent`. Each version is a kit arg (`--kit-arg ghVersion=…`
`azVersion` `jfVersion` `pwshVersion`) that drives the install, the build's
version check and the `provides` entry.

The Claude workload base already ships its own `gh` at `/usr/bin/gh`; the one
here sits in `/usr/local/bin`, which is earlier on `PATH`, so the pinned
version wins.

## Use it

```sh
sbx run <claude-workload> --kit ./devops-clis .
sbx kit inspect ./devops-clis        # resolved declarations
```

## Network access the kit declares

The sandbox is deny-by-default. The kit's runtime policy allows exactly:

| Purpose | Hosts |
|---|---|
| `gh` | `github.com`, `api.github.com`, `uploads.github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com` |
| `az` (public cloud) | `login.microsoftonline.com`, `management.azure.com`, `graph.microsoft.com` |
| `jf` | `infradock.jfrog.io` |
| `pwsh` | none |

The first time you create a sandbox with the kit, the runtime shows these as
the kit's permissions for you to approve.

## Azure CLI authentication

There is no browser inside the sandbox, so `az` signs in with the **device-code
flow**. The sign-in page opens on *your* machine, which is outside the sandbox's
network policy, so only the three Azure hosts above need to be reachable from
inside.

### 1. Make sure the Azure hosts are allowed

If the sandbox was created with this kit, they already are. If you added the kit
later, or a call is being refused, allow them from your **host** terminal
(`<sandbox-name>` is what `sbx ls` shows):

```sh
sbx policy allow network --sandbox <sandbox-name> \
  login.microsoftonline.com,management.azure.com,graph.microsoft.com
```

A blocked request comes back as HTTP 403 with an `Approval required for <host>`
or `Blocked by network policy` body. To see what was refused and to respond to
pending approvals:

```sh
sbx policy log <sandbox-name>
sbx policy approval ls
sbx policy approval respond <approval-id> --option <option-id>
```

### 2. Sign in (inside the sandbox)

```sh
az login --use-device-code
```

It prints something like:

```
To sign in, use a web browser to open the page https://login.microsoft.com/device
and enter the code ABCD1234 to authenticate.
```

Open that URL in a browser **on your own machine**, enter the code, and approve
the sign-in. `az` then finishes on its own. Plain `az login` does not work here:
it starts a browser and a localhost redirect, and the redirect would land on the
sandbox's localhost, not yours.

### 3. Check it worked

```sh
az account show
az account list -o table
az account set --subscription <name-or-id>
az group list -o table        # exercises management.azure.com
```

The kit sets `AZURE_CORE_LOGIN_EXPERIENCE_V2=off`, so `az login` never stops at
an interactive subscription picker (an agent can't answer it); it signs into
the default subscription and you switch with `az account set`.

### Things to know

- **Tokens live in `~/.azure`** and are lost when the sandbox is re-created.
  They survive stop/start.
- **Conditional Access can block device-code flow.** Many tenants do. If the
  sign-in page rejects the code with a policy message, device code is not an
  option for that tenant; ask your Entra admin for a service principal.
- **Service principal login** works from inside the sandbox
  (`az login --service-principal -u <app-id> -p <secret> --tenant <tenant-id>`),
  but the secret has to be present in the sandbox. It cannot be proxy-managed
  like the GitHub and JFrog tokens, because the sandbox boundary can only
  rewrite request *headers*, and Entra receives a client secret in the request
  *body*. Prefer device code for interactive use.
- **Other Azure hosts are not allowed by default.** Anything beyond sign-in and
  the management plane needs its host allowed the same way as step 1:

  | You want | Allow (examples) |
  |---|---|
  | Key Vault | `<vault>.vault.azure.net` |
  | Container Registry | `<registry>.azurecr.io`, `<registry>.<region>.data.azurecr.io` |
  | Storage | `<account>.blob.core.windows.net` (and `.file`, `.queue`, `.table`) |
  | AKS API server | the cluster FQDN, from `az aks show --query fqdn` |
  | `az extension add` | `aka.ms`, `azcliextensionsync.blob.core.windows.net`, and the host the wheel is served from (the error names it) |
  | Sovereign clouds | e.g. `login.microsoftonline.us` and `management.usgovcloudapi.net` (US Gov) |

  The host patterns in this table are from Microsoft's public endpoint naming
  and were not exercised against a live tenant.

## JFrog CLI against infradock.jfrog.io

`jf` can reach `https://infradock.jfrog.io` as soon as the sandbox is up
(`jf rt ping`), but anything beyond anonymous access needs a token.

**Recommended: bind an access token on the host.** The sandbox never sees the
real value; it gets a sentinel in `JFROG_ACCESS_TOKEN`, and the boundary swaps
in the real token on requests to `infradock.jfrog.io`:

```sh
sbx secret set jfrog --sandbox <sandbox-name> -t "<access token>"
```

Create the token in the JFrog Platform under *Administration → User Management
→ Access Tokens* (or your profile → *Generate Token*), scoped as narrowly as the
work allows. On every boot the kit then registers the instance:

```sh
jf config show        # server id: infradock
jf rt ping
```

**Without a bound token:** `jf config add infradock --url https://infradock.jfrog.io`
and sign in with `jf login` (browser-based, so it will not work in the sandbox)
or pass `--access-token`.

### Optional: use your Azure identity with JFrog (OIDC)

If a JFrog admin has configured an **OIDC integration** for Microsoft Entra ID
on infradock, you can trade an Azure token for a short-lived JFrog token
instead of storing a long-lived one. This needs the `az` sign-in above first.
It is a JFrog-side configuration (provider type, issuer, audience, identity
mapping) that this kit cannot do for you, and **it has not been tested against
infradock**:

```sh
AZ_TOKEN=$(az account get-access-token --resource <audience> --query accessToken -o tsv)
curl -sS -X POST https://infradock.jfrog.io/access/api/v1/oidc/token \
  -H 'Content-Type: application/json' \
  -d "{\"grant_type\":\"urn:ietf:params:oauth:grant-type:token-exchange\",
       \"subject_token_type\":\"urn:ietf:params:oauth:token-type:id_token\",
       \"subject_token\":\"$AZ_TOKEN\",
       \"provider_name\":\"<oidc-provider-name>\"}"
```

`<audience>` and `<oidc-provider-name>` come from the integration your admin
created. The response's `access_token` can go to
`jf config add infradock --url https://infradock.jfrog.io --access-token …`.
This uses only hosts the kit already allows.

## PowerShell

`pwsh` runs through a small launcher that sets .NET to invariant-globalization
mode (the Claude base has no ICU libraries), and turns off telemetry and update
checks. Each setting can be overridden by exporting the variable first.
Culture-specific formatting is therefore unavailable. The PowerShell Gallery
(`www.powershellgallery.com`) is not allowed by default, so `Install-Module`
fails until you allow that host.

## Building and verifying

```sh
cd devops-clis

# 1. validate + build (the descriptor is checked first)
docker buildx build . -f devops-clis.yaml --output type=cacheonly

# 2. export a layout and judge it
docker buildx build . -f devops-clis.yaml -t devops-clis:1.0.0 \
  --output type=oci,dest=/tmp/devops-clis-layout,tar=false
kit-tck validate --layout /tmp/devops-clis-layout 1.0.0

# 3. compose onto the Claude workload and run each tool
sbx run <claude-workload> --kit ./devops-clis --detached --name t .
sbx exec t sh -c 'gh --version; az version; jf --version; pwsh -v'
```

The recipe needs to reach `github.com`, `pypi.org`, `releases.jfrog.io` **and
`releases-cdn.jfrog.io`** (the JFrog binary redirects there), plus Docker Hub and
`dhi.io` for the base images. A builder behind a TLS-intercepting proxy can pass
the proxy CA as `--secret id=build-ca,src=<ca.pem>`; it is trusted in the build
stage only and never reaches the overlay.

Building for both architectures runs the version checks under emulation on a
single-arch builder. If PowerShell's check crashes under QEMU, build natively
per architecture.

## Retargeting at another JFrog instance

The host is written in three places in `devops-clis.yaml`: the network allow
list, the `jfrog` credential's `inject` domain, and the startup hook's `--url`.
Change all three together; a credential whose `inject` domain is not in the
allow list is refused at validation.
