# jamf-onprem-prestage-generator

> Sign packages and generate Jamf-compatible manifests for **on-prem
> Jamf Pro prestage / zero-touch enrollment** installs — no Cloud
> Distribution Point required.

A small macOS shell script that automates the "fetch → sign → manifest"
workflow for packages you want to install during Jamf Pro **prestage /
zero-touch enrollment**.

It will:

1. Collect the packages to process:
   - the latest `.pkg` release asset from a list of GitHub repositories
     (defaults to [`jamf/Setup-Manager`](https://github.com/jamf/Setup-Manager)
     and [`Jamf-Concepts/setup-checklist`](https://github.com/Jamf-Concepts/setup-checklist)),
     and/or
   - locally built packages you pass with `--local-pkg`, for example a
     Platform SSO extension you build and sign yourself.
2. Get [`CreatePKGManifest.sh`](https://github.com/mvdbent/Manifest),
   either downloaded or from a reviewed local copy (`--manifest-script`).
3. Code-sign every package with `productsign`, using a signing
   certificate/CA of your choice.
4. Generate a manifest for each signed package and rename/move it into
   the working directory, ready to upload alongside the signed `.pkg`.

> Why sign the packages? Jamf Pro prestage installs (packages installed
> during Setup Assistant, before a user is logged in) require the
> package to be signed and referenced via a manifest so the Mac can
> verify it before installing it.

> **This is only needed for Jamf Pro on-prem installations.** Jamf Cloud
> includes a Cloud Distribution Point, which already handles signing and
> hosting for prestage packages automatically. On-prem Jamf Pro instances
> don't have a Cloud Distribution Point, so packages used for prestage
> installs must be manually signed and paired with a manifest file
> (pointing at wherever you host the package yourself) — which is exactly
> what this script automates.

---

## Requirements

- macOS (the script uses `productsign` and `security`, which are
  macOS-only)
- `curl`
- `productsign` (part of Xcode Command Line Tools)
- A signing certificate/identity in your keychain (see below)
- Optional: [`jq`](https://jqlang.github.io/jq/) — if installed, it's
  used for more reliable GitHub API parsing; the script falls back to
  `grep`/`sed` if `jq` isn't available.

---

## Usage

```bash
chmod +x jamf-onprem-prestage-generator.sh
./jamf-onprem-prestage-generator.sh
```

Without options, the script processes the GitHub releases from `REPOS`
and prompts for:

- **Upload URL** — the base URL where the *signed* packages will be
  hosted once you upload them (e.g. a CDN or any other publicly
  reachable distribution point). The script appends the signed
  package's filename to this URL when building the manifest. The URL
  must be reachable from a Mac in Setup Assistant, before any VPN is up.
- **Signing CA Name** — the name of the certificate in your keychain to
  sign with (see [Configuring the Signing CA](#configuring-the-signing-ca)
  below).

All output (downloaded packages, signed packages, and manifests) is
written to a timestamped folder under `~/Downloads/JamfBuild_<timestamp>`.

### Options

| Option | Environment variable | Purpose |
| --- | --- | --- |
| `--signing-ca "<Name>"` | `SIGNING_CA` | Signing identity for `productsign` |
| `--upload-url "<URL>"` | – | Base URL the signed packages will be hosted at |
| `--local-pkg "<path>"` | – | Process a locally built `.pkg` (repeatable) |
| `--with-github` | – | Also process the GitHub releases when local packages are given |
| `--manifest-script "<path>"` | `MANIFEST_SCRIPT_PATH` | Use a local copy of `CreatePKGManifest.sh` instead of downloading it |
| `--temp-dir "<path>"` | `TEMP_DIR` | Working directory for downloads and output |
| – | `GITHUB_TOKEN` | Optional token against GitHub API rate limits |
| `-h`, `--help` | – | Show the help text |

Command-line flags win over environment variables. Options that need a
value stop the run with a clear message when the value is missing.

### Which packages are processed

| Call | Processes |
| --- | --- |
| no `--local-pkg` | GitHub releases only (default) |
| `--local-pkg` | local packages only |
| `--local-pkg` + `--with-github` | GitHub releases and local packages |

### Example output

After a run for two packages, the working directory looks like this:

```
/Users/stefan/Downloads/JamfBuild_20260831_154752
.rwxr-xr-x northalpha staff 3.0 KB Mon Aug 31 15:47:55 2026  CreatePKGManifest.sh
.rw-r--r-- northalpha wheel 753 B  Mon Aug 31 15:48:14 2026  manifest-Setup.Checklist-1.1-78.signed.pkg.plist
.rw-r--r-- northalpha wheel 754 B  Mon Aug 31 15:48:13 2026  manifest-Setup.Manager-1.4.7-652.signed.pkg.plist
.rw-r--r-- northalpha staff 8.5 MB Mon Aug 31 15:47:55 2026  Setup.Checklist-1.1-78.pkg
.rw-r--r-- northalpha staff 8.5 MB Mon Aug 31 15:48:13 2026  Setup.Checklist-1.1-78.signed.pkg
.rw-r--r-- northalpha staff 1.8 MB Mon Aug 31 15:47:53 2026  Setup.Manager-1.4.7-652.pkg
.rw-r--r-- northalpha staff 1.8 MB Mon Aug 31 15:48:12 2026  Setup.Manager-1.4.7-652.signed.pkg
```

For each package, downloaded or local, you get:
- the original, unsigned `.pkg` (kept for reference; local packages are
  copied in, your original stays untouched)
- a `.signed.pkg` — the one you actually upload to your distribution
  point/host
- a `manifest-<signed-pkg-name>.plist` — upload this alongside the
  signed package and reference it in your Jamf Pro prestage
  configuration

`CreatePKGManifest.sh` itself is also left in the folder since it's
reused for every package in the same run.

---

### Non-interactive usage

Both prompts can be skipped with flags or environment variables, which
is useful for CI or scripted runs:

```bash
./jamf-onprem-prestage-generator.sh \
  --upload-url "https://cdn.example.com/packages/" \
  --signing-ca "Developer ID Installer: Your Org (TEAMID)"
```

or via environment variables:

```bash
export SIGNING_CA="Developer ID Installer: Your Org (TEAMID)"
export GITHUB_TOKEN="ghp_..."   # optional, see below
./jamf-onprem-prestage-generator.sh --upload-url "https://cdn.example.com/packages/"
```

Run `./jamf-onprem-prestage-generator.sh --help` for the full list of options.

---

## Locally built packages

Some packages you need during prestage are not published as GitHub
releases, for example a Platform SSO extension you build and sign
yourself. Pass them with `--local-pkg` (repeatable). They are copied
into the working directory and signed and given a manifest just like
the downloaded packages. Relative paths work.

Only your own package:

```bash
./jamf-onprem-prestage-generator.sh \
  --local-pkg ~/build/WebloginSSO-2.7.pkg \
  --manifest-script ./vendor/CreatePKGManifest.sh \
  --upload-url "https://dp.example.com/packages/" \
  --signing-ca "Developer ID Installer: Your Org (TEAMID)"
```

Your own package plus Setup Manager and Setup Checklist in one run:

```bash
./jamf-onprem-prestage-generator.sh \
  --local-pkg ~/build/WebloginSSO-2.7.pkg \
  --with-github \
  --upload-url "https://dp.example.com/packages/" \
  --signing-ca "Developer ID Installer: Your Org (TEAMID)"
```

Things to know:

- **Signatures:** If a package already carries a Developer ID Installer
  signature from your build, re-signing it with the same identity does
  no harm. If you sign with Jamf Pro's built-in CA instead, the app
  inside the package still has to be signed with Developer ID and
  notarized for macOS to load an app extension from it.
- **Checks before anything runs:** a missing file, a path that does
  not end in `.pkg`, or a missing manifest script stop the run before
  any download.
- **Name clashes:** two packages with the same file name stop the run,
  because both would end up as the same file in the working directory.

---

## Configuring the Signing CA

The signing identity is **not hardcoded** — it's fully configurable, in
order of precedence:

1. `--signing-ca "<Name>"` command-line flag
2. `SIGNING_CA` environment variable
3. Interactive prompt (falls back to the `DEFAULT_SIGNING_CA` value set
   at the top of the script, `JamfSign` by default)

The value must match the **Common Name** of a certificate/identity
already present in your keychain, exactly as `productsign` expects it.
The script verifies the certificate exists before it starts signing
packages, so a typo fails fast instead of failing partway through.

### Where do I get a signing certificate?

The easiest way to get a certificate suitable for signing packages used
in a Jamf Pro prestage install is to generate one from **Jamf Pro's
built-in CA**. Jamf has a step-by-step guide for this:

➡️ [Creating a Signing Certificate Using Jamf Pro's Built-in CA to Use for Signing Configuration Profiles and Packages](https://learn.jamf.com/r/en-US/technical-articles/Creating_a_Signing_Certificate_Using_Jamf_Pros_Built-in_CA_to_Use_for_Signing_Configuration_Profiles_and_Packages)

In short, Jamf Pro can act as its own certificate authority and issue a
signing certificate/private key pair you download and import into the
keychain on the Mac running this script. That certificate's Common Name
is what you pass as `SIGNING_CA`. A `Developer ID Installer` certificate
from your Apple Developer account also works if you already have one.

---

## GitHub API rate limits

When GitHub releases are processed, the script calls the unauthenticated
GitHub REST API (`api.github.com/repos/<repo>/releases/latest`), which
is limited to 60 requests/hour per IP. If you hit that limit (e.g.
running this frequently, or from a shared IP/CI runner), set a
[personal access token](https://github.com/settings/tokens) as
`GITHUB_TOKEN` before running the script — no special scopes are needed
for public repositories:

```bash
export GITHUB_TOKEN="gh_xxxxxxxxxxxxxxxxxxxx"
```

Runs with only `--local-pkg` make no GitHub API calls.

---

## Customizing the repository list

Edit the `REPOS` array near the top of the script to fetch from
different (or additional) repositories:

```bash
REPOS=(
    "jamf/Setup-Manager"
    "Jamf-Concepts/setup-checklist"
    "your-org/your-repo"
)
```

Each entry must be a public GitHub repository (`owner/repo`) whose
**latest release** includes a `.pkg` asset. For packages that are not
GitHub releases, use `--local-pkg` instead of editing this list.

---

## Known limitations / things to be aware of

- **Latest release only.** The script always takes the latest GitHub
  release, not a pinned version — re-running it later may pull a newer
  package.
- **First `.pkg` asset wins.** If a release has more than one `.pkg`
  asset (e.g. separate Intel/Apple Silicon builds), the script uses the
  first one returned by the GitHub API. If you need a specific asset,
  adjust the `jq`/`grep` filter in the script.
- **Trusts `CreatePKGManifest.sh` at runtime by default.** Unless you
  pass `--manifest-script`, the script downloads and executes
  [`mvdbent/Manifest`'s `CreatePKGManifest.sh`](https://github.com/mvdbent/Manifest)
  from `raw.githubusercontent.com` on every run. For strict supply-chain
  requirements, review a copy once and point `--manifest-script` at it.
- **Output is never deleted.** Each run creates a new timestamped
  folder under `~/Downloads`; nothing is cleaned up automatically, so
  old build folders will accumulate over time.

---

## Changelog

### 1.3.0
- Added `--local-pkg <path>` (repeatable) to sign and create manifests
  for locally built packages that are not GitHub releases.
- Local packages skip the GitHub release download; `--with-github`
  processes both in one run.
- Added `--manifest-script <path>` / `MANIFEST_SCRIPT_PATH` to use a
  reviewed local copy of `CreatePKGManifest.sh`.
- Options that take a value now fail with a clear message when the
  value is missing, and the run stops if there is no package to process.

### 1.2.0
- Renamed the script/repo to `jamf-onprem-prestage-generator` to make
  its scope clear: signing + manifest generation for **on-prem** Jamf
  Pro prestage installs. (Jamf Cloud's Cloud Distribution Point handles
  this automatically, so Jamf Cloud customers don't need this script.)

### 1.1.1
- Fixed an `unbound variable` crash on macOS's default Bash (3.2) when
  `GITHUB_TOKEN` was not set. Bash versions older than 4.4 treat
  expanding an *empty* array under `set -u` as an error; the optional
  curl auth-header array is now expanded with a compatibility guard so
  it works whether or not `GITHUB_TOKEN` is set, on both old and new
  Bash.

### 1.1.0
- Made the signing CA fully configurable: `--signing-ca` flag,
  `SIGNING_CA` environment variable, and a `DEFAULT_SIGNING_CA` config
  variable, in addition to the original interactive prompt.
- Added pre-flight checks: confirms the script is running on macOS,
  confirms `curl`/`productsign`/`security` are available, and verifies
  the chosen signing certificate exists in the keychain *before*
  signing any packages.
- Added optional `GITHUB_TOKEN` support to avoid unauthenticated GitHub
  API rate limits.
- Switched GitHub release-asset parsing to `jq` when available, with a
  fallback to the original `grep`/`sed` parsing.
- Fixed a potential bug where a stale `/Users/Shared/manifest.plist`
  from a previous run/iteration could be picked up and mis-attributed
  to the current package if `CreatePKGManifest.sh` failed silently; the
  script now removes any existing manifest before each run of the tool.
- Added `--upload-url` and `--temp-dir` flags for non-interactive use,
  and `-h`/`--help` usage text.
- Added upload URL validation and consistent variable quoting.

### 1.0.0
- Initial version: fetch the latest `.pkg` from a fixed repo list, sign
  with a hardcoded/prompted CA name, and generate a manifest via
  `CreatePKGManifest.sh`.

---

## Credits

Originally written by the repo owner; refactored and documented
(configurable signing CA, pre-flight checks, local packages, bug fixes,
README, and changelog) with the help of Claude (Anthropic).

## License

MIT — see [LICENSE](LICENSE). Use it, modify it, sell it, do whatever
you like with it.
