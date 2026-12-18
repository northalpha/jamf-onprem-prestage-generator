#!/bin/bash
#
# jamf-onprem-prestage-generator.sh
#
# Downloads the latest .pkg release from a list of GitHub repositories,
# code-signs each package with a Developer ID Installer / Jamf Signing CA
# certificate, and generates a Jamf-compatible manifest.plist for each
# package (via mvdbent/Manifest) so the packages can be used for
# prestage / zero-touch enrollment installs.
#
# Repository: https://github.com/northalpha/jamf-onprem-prestage-generator
# License: MIT
# --- Version -----------------------------------------------------------
SCRIPT_VERSION="1.3.0"
#
# --- Changelog -----------------------------------------------------------
# 1.3.0 (2026-12-18)
#   - Added --local-pkg <path> (repeatable): sign and create manifests for
#     locally built packages (e.g. a self-built Platform SSO extension)
#     that are not published as GitHub releases.
#     As soon as one --local-pkg is given, the GitHub release download is
#     skipped; add --with-github to process both in one run.
#   - Added --manifest-script <path> (or MANIFEST_SCRIPT_PATH) to use a
#     reviewed local copy of CreatePKGManifest.sh instead of downloading
#     it from raw.githubusercontent.com on every run.
#   - Options that take a value now fail with a clear message when the
#     value is missing; the run aborts if there is no package to process.
#
# 1.2.0 (2026-08-31)
#   - Renamed the script/repo to jamf-onprem-prestage-generator to
#     clarify its scope: signing + manifest generation for on-prem
#     Jamf Pro prestage installs (Jamf Cloud's Cloud Distribution Point
#     handles this automatically and does not need this script).
#
# 1.1.1 (2026-08-31)
#   - Fixed "unbound variable" error on macOS's default Bash 3.2 when
#     GITHUB_TOKEN was not set: expanding an empty array under `set -u`
#     is fatal in Bash < 4.4, so the optional curl auth-header array is
#     now expanded with the `${arr[@]+"${arr[@]}"}` guard.
#
# 1.1.0 (2026-08-31)
#   - Added configurable signing CA: --signing-ca flag, SIGNING_CA env var,
#     and a DEFAULT_SIGNING_CA config variable, in addition to the
#     interactive prompt (previously the prompt was the only option).
#   - Added pre-flight checks: macOS check, required tool checks
#     (curl, productsign, security), and verification that the chosen
#     signing identity actually exists in the keychain before signing.
#   - Added optional GITHUB_TOKEN support to avoid unauthenticated
#     GitHub API rate limits.
#   - Switched release-asset parsing to jq when available (falls back to
#     the original grep/sed parsing if jq is not installed).
#   - Guarded against stale manifest.plist files being picked up from a
#     previous run/iteration (removes /Users/Shared/manifest.plist before
#     each CreatePKGManifest.sh invocation so a silent failure can't
#     silently reuse an old manifest).
#   - Added `set -u` and stricter error handling; added a cleanup trap.
#   - Added -h/--help usage output and a --temp-dir override.
#   - Quoted all variable expansions and validated the upload URL format.
#
# 1.0.0
#   - Initial version: fetch latest .pkg from a fixed repo list, sign
#     with a hardcoded/prompted CA, generate manifest via
#     CreatePKGManifest.sh.
#
# -------------------------------------------------------------------------

set -u

# --- Configuration -------------------------------------------------------

# Default signing identity (Common Name of the certificate in your
# keychain) used to sign the .pkg files with `productsign`. This is only
# a *default* - it can be overridden without editing this file, see
# "Configuring the Signing CA" in the README.
#
# The easiest way to get a signing certificate suitable for signing
# packages used in a Jamf Pro prestage install is to create a Jamf Pro
# built-in CA signing certificate, see:
# https://learn.jamf.com/r/en-US/technical-articles/Creating_a_Signing_Certificate_Using_Jamf_Pros_Built-in_CA_to_Use_for_Signing_Configuration_Profiles_and_Packages
DEFAULT_SIGNING_CA="JamfSign"

# Repositories to fetch the latest .pkg release asset from.
REPOS=(
    "jamf/Setup-Manager"
    "Jamf-Concepts/setup-checklist"
)

# Manifest tool used to generate manifest.plist files for Jamf.
MANIFEST_SCRIPT_URL="https://raw.githubusercontent.com/mvdbent/Manifest/main/CreatePKGManifest.sh"

# Working directory for downloads/output. Can be overridden with
# --temp-dir or the TEMP_DIR env var.
TEMP_DIR="${TEMP_DIR:-$HOME/Downloads/JamfBuild_$(date +%Y%m%d_%H%M%S)}"

# --- CLI argument parsing -------------------------------------------------

SIGNING_CA="${SIGNING_CA:-}"
UPLOAD_URL_ARG=""
LOCAL_PKGS=()
WITH_GITHUB=0
MANIFEST_SCRIPT_PATH="${MANIFEST_SCRIPT_PATH:-}"

print_usage() {
    cat <<EOF
jamf-onprem-prestage-generator.sh [options]

Options:
  --signing-ca "<Name>"   Name of the signing certificate/identity to use
                          with productsign. Overrides SIGNING_CA env var
                          and the interactive prompt.
  --upload-url "<URL>"    Base URL the signed packages will be hosted at.
                          Overrides the interactive prompt.
  --local-pkg "<path>"    Process a locally built .pkg (repeatable). With
                          at least one local package, the GitHub release
                          download is skipped unless --with-github is set.
  --with-github           Also download the GitHub releases when local
                          packages are given.
  --manifest-script "<path>"
                          Use this local copy of CreatePKGManifest.sh
                          instead of downloading it. Overrides the
                          MANIFEST_SCRIPT_PATH env var.
  --temp-dir "<path>"     Working directory for downloads/output.
  -h, --help              Show this help text and exit.

Configuration precedence for the signing CA (highest wins):
  1. --signing-ca flag
  2. SIGNING_CA environment variable
  3. Interactive prompt (defaults to "${DEFAULT_SIGNING_CA}")

Version: ${SCRIPT_VERSION}
EOF
}

# Exit with a clear message when an option that needs a value has none.
require_value() {
    if [ "$2" -lt 2 ]; then
        echo "Error: option $1 requires a value."
        print_usage
        exit 1
    fi
}

# Turn a relative path into an absolute one, because the script changes
# into the working directory before it uses these paths.
to_absolute() {
    case "$1" in
        /*) echo "$1" ;;
        *) echo "$PWD/$1" ;;
    esac
}

while [ $# -gt 0 ]; do
    case "$1" in
        --signing-ca)
            require_value "$1" $#
            SIGNING_CA="$2"
            shift 2
            ;;
        --upload-url)
            require_value "$1" $#
            UPLOAD_URL_ARG="$2"
            shift 2
            ;;
        --local-pkg)
            require_value "$1" $#
            LOCAL_PKGS+=("$(to_absolute "$2")")
            shift 2
            ;;
        --with-github)
            WITH_GITHUB=1
            shift
            ;;
        --manifest-script)
            require_value "$1" $#
            MANIFEST_SCRIPT_PATH="$2"
            shift 2
            ;;
        --temp-dir)
            require_value "$1" $#
            TEMP_DIR="$2"
            shift 2
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            print_usage
            exit 1
            ;;
    esac
done

# --- Pre-flight checks -----------------------------------------------------

if [ "$(uname -s)" != "Darwin" ]; then
    echo "Error: this script uses 'productsign' and 'security', which are"
    echo "macOS-only tools. Please run it on a Mac."
    exit 1
fi

for tool in curl productsign security; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Error: required tool '$tool' was not found in PATH."
        exit 1
    fi
done

HAVE_JQ=0
if command -v jq >/dev/null 2>&1; then
    HAVE_JQ=1
fi

# Check local packages before any download, so a typo fails fast.
for PKG in ${LOCAL_PKGS[@]+"${LOCAL_PKGS[@]}"}; do
    case "$PKG" in
        *.pkg) ;;
        *)
            echo "Error: --local-pkg expects a .pkg file: $PKG"
            exit 1
            ;;
    esac
    if [ ! -f "$PKG" ]; then
        echo "Error: local package not found: $PKG"
        exit 1
    fi
done

# GitHub releases are fetched when no local package is given, or when
# --with-github asks for both.
USE_GITHUB=1
if [ ${#LOCAL_PKGS[@]} -gt 0 ] && [ "$WITH_GITHUB" -eq 0 ]; then
    USE_GITHUB=0
fi

if [ -n "$MANIFEST_SCRIPT_PATH" ]; then
    MANIFEST_SCRIPT_PATH="$(to_absolute "$MANIFEST_SCRIPT_PATH")"
    if [ ! -f "$MANIFEST_SCRIPT_PATH" ]; then
        echo "Error: manifest script not found: $MANIFEST_SCRIPT_PATH"
        exit 1
    fi
fi

mkdir -p "$TEMP_DIR" || { echo "Error: could not create $TEMP_DIR"; exit 1; }
cd "$TEMP_DIR" || exit 1

cleanup() {
    # Nothing is deleted on exit by design - the working directory is left
    # in place so downloaded packages, signed packages and manifests (or
    # partial output, for troubleshooting a failed run) remain available.
    :
}
trap cleanup EXIT

echo "----------------------------------------------------------"
echo "jamf-onprem-prestage-generator v${SCRIPT_VERSION}"
echo "Working directory: $TEMP_DIR"
echo "----------------------------------------------------------"

DOWNLOADED_FILES=()

# --- 1. Fetch and download all packages ----------------------------------

CURL_AUTH_ARGS=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
    CURL_AUTH_ARGS=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

if [ "$USE_GITHUB" -eq 0 ]; then
    echo "Skipping GitHub releases (local packages given; add --with-github to include them)."
    REPOS=()
fi

for REPO in ${REPOS[@]+"${REPOS[@]}"}; do
    echo "----------------------------------------------------------"
    echo "Processing Repository: $REPO"

    RELEASE_JSON=$(curl -s "${CURL_AUTH_ARGS[@]+"${CURL_AUTH_ARGS[@]}"}" "https://api.github.com/repos/$REPO/releases/latest")

    if [ "$HAVE_JQ" -eq 1 ]; then
        LATEST_URL=$(echo "$RELEASE_JSON" | jq -r '[.assets[]?.browser_download_url | select(endswith(".pkg"))][0] // empty')
    else
        LATEST_URL=$(echo "$RELEASE_JSON" | \
            grep "browser_download_url" | \
            grep ".pkg" | \
            head -n 1 | \
            sed 's/.*"\(.*\)".*/\1/')
    fi

    if [ -z "$LATEST_URL" ]; then
        echo "Error: Could not extract a valid .pkg URL for $REPO."
        echo "Hint: check that a release exists with a .pkg asset, and that"
        echo "you are not being rate-limited by the GitHub API (set"
        echo "GITHUB_TOKEN to raise the rate limit)."
        exit 1
    fi

    FILENAME=$(basename "$LATEST_URL")
    echo "Found: $FILENAME"
    echo "Downloading..."
    curl -L -O "$LATEST_URL"
    if [ ! -f "$FILENAME" ]; then
        echo "Error: Download failed for $FILENAME."
        exit 1
    fi
    DOWNLOADED_FILES+=("$FILENAME")
done

# --- 1b. Add locally built packages ---------------------------------------

for PKG in ${LOCAL_PKGS[@]+"${LOCAL_PKGS[@]}"}; do
    FILENAME=$(basename "$PKG")
    echo "----------------------------------------------------------"
    echo "Adding local package: $PKG"
    if [ -e "$FILENAME" ]; then
        echo "Error: $FILENAME already exists in $TEMP_DIR (name clash)."
        exit 1
    fi
    cp "$PKG" "$FILENAME" || { echo "Error: could not copy $PKG"; exit 1; }
    DOWNLOADED_FILES+=("$FILENAME")
done

if [ ${#DOWNLOADED_FILES[@]} -eq 0 ]; then
    echo "Error: no packages to process."
    exit 1
fi

# --- 2. Get manifest tool --------------------------------------------------

echo ""
if [ -n "$MANIFEST_SCRIPT_PATH" ]; then
    echo "[Step 2/5] Using local Manifest Tool: $MANIFEST_SCRIPT_PATH"
    cp "$MANIFEST_SCRIPT_PATH" CreatePKGManifest.sh || {
        echo "Error: could not copy $MANIFEST_SCRIPT_PATH."
        exit 1
    }
else
    echo "[Step 2/5] Downloading Manifest Tool..."
    curl -L -O "$MANIFEST_SCRIPT_URL"
fi
if [ ! -f "CreatePKGManifest.sh" ]; then
    echo "Error: Failed to get CreatePKGManifest.sh."
    exit 1
fi
chmod +x CreatePKGManifest.sh

# --- 3. Resolve user inputs (upload URL + signing CA) ----------------------

echo ""
if [ -n "$UPLOAD_URL_ARG" ]; then
    BASE_UPLOAD_URL="$UPLOAD_URL_ARG"
else
    read -p "Enter the upload URL (e.g., https://yourserver.com/path/): " BASE_UPLOAD_URL
fi

if [ -z "$BASE_UPLOAD_URL" ]; then
    echo "Error: an upload URL is required."
    exit 1
fi

case "$BASE_UPLOAD_URL" in
    http://*|https://*) ;;
    *)
        echo "Error: upload URL must start with http:// or https://"
        exit 1
        ;;
esac
echo "Note: The script will append the filename to this URL."

if [ -z "$SIGNING_CA" ]; then
    read -p "Enter Signing CA Name [$DEFAULT_SIGNING_CA]: " SIGNING_CA
    SIGNING_CA=${SIGNING_CA:-$DEFAULT_SIGNING_CA}
fi
echo "Using signing identity: $SIGNING_CA"

# Verify the signing identity actually exists before we try to use it on
# every package - fail fast with a clear message instead of failing on
# the first productsign call.
if ! security find-certificate -c "$SIGNING_CA" >/dev/null 2>&1; then
    echo "Error: no certificate matching '$SIGNING_CA' was found in your keychain."
    echo "See the README for how to create/import a Jamf Signing CA certificate."
    exit 1
fi

# --- 4. Process each file (sign and manifest) -------------------------------

for FILENAME in "${DOWNLOADED_FILES[@]}"; do
    SIGNED_PKG="${FILENAME%.*}.signed.pkg"

    echo "----------------------------------------------------------"
    echo "Processing: $FILENAME"

    # Signing
    echo "[Step 3/5] Signing with $SIGNING_CA..."
    productsign --sign "$SIGNING_CA" "$FILENAME" "$SIGNED_PKG"
    if [ $? -ne 0 ]; then
        echo "Error: productsign failed for $FILENAME."
        exit 1
    fi

    # Manifest Creation
    echo "[Step 4/5] Creating manifest..."
    CLEAN_BASE_URL="${BASE_UPLOAD_URL%/}"
    FULL_UPLOAD_URL="${CLEAN_BASE_URL}/${SIGNED_PKG}"

    # Remove any manifest.plist left behind by a previous iteration/run so
    # a silently-failing CreatePKGManifest.sh can't cause a stale manifest
    # to be picked up and mis-attributed to this package.
    SOURCE_MANIFEST="/Users/Shared/manifest.plist"
    rm -f "$SOURCE_MANIFEST"

    ./CreatePKGManifest.sh "$SIGNED_PKG" "$FULL_UPLOAD_URL"
    if [ $? -eq 0 ]; then
        if [ -f "$SOURCE_MANIFEST" ]; then
            mv "$SOURCE_MANIFEST" "$TEMP_DIR/manifest-$SIGNED_PKG".plist
            echo "Success: Moved and renamed manifest to $TEMP_DIR/manifest-$SIGNED_PKG.plist"
        else
            echo "Warning: Manifest file was not found at $SOURCE_MANIFEST"
        fi
    else
        echo "Error: Manifest creation failed for $FILENAME."
        exit 1
    fi
done

echo "----------------------------------------------------------"
echo "[Step 5/5] Done. Output is in: $TEMP_DIR"
echo "----------------------------------------------------------"
