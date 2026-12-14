#!/bin/sh

# Downloads the latest cidrmgr release from GitHub, extracts the binary,
# and aggregates ipverse IPv4/IPv6 files for GitHub Actions.

set -eu

REPO="Viktor45/cidrmgr"
API_URL="https://api.github.com/repos/$REPO/releases/latest"
LATEST_URL="https://github.com/$REPO/releases/latest"
BINARY_NAME="cidrmgr"
BINARY_TARBALL="cidrmgr.tar.gz"
BINARY_PATH="./$BINARY_NAME"
INPUT_IPV4="ipverse/ipv4.txt"
INPUT_IPV6="ipverse/ipv6.txt"
OUTPUT_IPV4="ipverse/ipv4-agg.txt"
OUTPUT_IPV6="ipverse/ipv6-agg.txt"
MERGED_OUTPUT="ipverse/merged-agg.txt"
API_TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

# http_get URL DEST [AUTH_TOKEN]
http_get() {
  url="$1"
  dest="$2"
  token="${3:-}"

  if command -v curl >/dev/null 2>&1; then
    if [ -n "$token" ]; then
      curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused \
        -H "Authorization: Bearer $token" \
        -H "Accept: application/vnd.github+json" \
        "$url" -o "$dest"
    else
      curl -fsSL --retry 3 --retry-delay 3 --retry-connrefused "$url" -o "$dest"
    fi
  elif command -v wget >/dev/null 2>&1; then
    if [ -n "$token" ]; then
      wget --header="Authorization: Bearer $token" \
        --header="Accept: application/vnd.github+json" \
        --retry-connrefused --waitretry=3 --tries=3 \
        --retry-on-http-error=429,500,502,503,504 -q -O "$dest" "$url"
    else
      wget --retry-connrefused --waitretry=3 --tries=3 \
        --retry-on-http-error=429,500,502,503,504 -q -O "$dest" "$url"
    fi
  else
    fail "curl or wget is required to download the cidrmgr release"
  fi
}

detect_platform() {
  case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *) fail "Unsupported OS: $(uname -s)" ;;
  esac

  case "$(uname -m)" in
    x86_64|amd64) arch=x86_64 ;;
    aarch64|arm64) arch=arm64 ;;
    armv7*|armv6*) arch=arm ;;
    *) fail "Unsupported architecture: $(uname -m)" ;;
  esac
}

# Resolve the latest release tag via the github.com redirect. This avoids the
# unauthenticated api.github.com rate limit (60 requests/hour per IP).
get_latest_tag() {
  if ! command -v curl >/dev/null 2>&1; then
    return 1
  fi
  effective_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$LATEST_URL" 2>/dev/null) || return 1
  case "$effective_url" in
    */releases/tag/*)
      tag="${effective_url##*/releases/tag/}"
      [ -n "$tag" ] || return 1
      printf '%s\n' "$tag"
      ;;
    *)
      return 1
      ;;
  esac
}

# Resolve the latest release asset via the GitHub API (uses GITHUB_TOKEN if set).
get_asset_url_from_api() {
  json_file=$(mktemp)
  if ! http_get "$API_URL" "$json_file" "$API_TOKEN"; then
    rm -f "$json_file"
    return 1
  fi
  if [ ! -s "$json_file" ]; then
    rm -f "$json_file"
    return 1
  fi
  asset=$(grep '"browser_download_url"' "$json_file" \
    | sed -E 's/.*"browser_download_url"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/' \
    | grep -E "${BINARY_NAME}_[^/]+_${os}_${arch}\.tar\.gz" \
    | head -n 1 || true)
  rm -f "$json_file"
  [ -n "$asset" ] || return 1
  printf '%s\n' "$asset"
}

if [ ! -f "$INPUT_IPV4" ]; then
  fail "$INPUT_IPV4 not found"
fi

if [ ! -f "$INPUT_IPV6" ]; then
  fail "$INPUT_IPV6 not found"
fi

detect_platform

asset_url=""
if tag=$(get_latest_tag); then
  version="${tag#v}"
  candidate="https://github.com/$REPO/releases/download/$tag/${BINARY_NAME}_${version}_${os}_${arch}.tar.gz"
  printf 'Latest release tag: %s\n' "$tag"
  printf 'Detecting release asset for %s-%s...\n' "$os" "$arch"
  if http_get "$candidate" "$BINARY_TARBALL"; then
    asset_url="$candidate"
  else
    printf 'Direct download of %s failed, falling back to GitHub API...\n' "$candidate" >&2
    rm -f "$BINARY_TARBALL"
  fi
fi

if [ -z "$asset_url" ]; then
  printf 'Detecting release asset for %s-%s via GitHub API...\n' "$os" "$arch"
  if ! asset_url=$(get_asset_url_from_api); then
    fail "Could not resolve a ${BINARY_NAME} release asset for ${os}/${arch}"
  fi
  printf 'Downloading cidrmgr from %s\n' "$asset_url"
  http_get "$asset_url" "$BINARY_TARBALL" || fail "Failed to download $asset_url"
fi

tar -xzf "$BINARY_TARBALL" "$BINARY_NAME" || fail "Failed to extract $BINARY_NAME from $BINARY_TARBALL"
rm -f "$BINARY_TARBALL"

if [ ! -f "$BINARY_PATH" ]; then
  fail "Failed to extract $BINARY_NAME from release archive"
fi

chmod +x "$BINARY_PATH"

printf 'Running cidrmgr merge on %s -> %s\n' "$INPUT_IPV4" "$OUTPUT_IPV4"
./$BINARY_NAME merge -i "$INPUT_IPV4" -o "$OUTPUT_IPV4"

printf 'Running cidrmgr merge on %s -> %s\n' "$INPUT_IPV6" "$OUTPUT_IPV6"
./$BINARY_NAME merge -i "$INPUT_IPV6" -o "$OUTPUT_IPV6"

printf 'Merging aggregated files into %s\n' "$MERGED_OUTPUT"
cat "$OUTPUT_IPV4" "$OUTPUT_IPV6" > "$MERGED_OUTPUT"

printf 'Done. Generated %s, %s, and %s\n' "$OUTPUT_IPV4" "$OUTPUT_IPV6" "$MERGED_OUTPUT"
