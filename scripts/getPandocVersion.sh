#!/usr/bin/env bash
set -euo pipefail

# With some inputs from https://github.com/pandoc-extras/pandoc-portable

VERSION="${VERSION:-${1:-}}"
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
  echo "Usage: VERSION=X.Y.Z $0 [X.Y.Z]" >&2
  echo "Error: invalid or missing VERSION: '${VERSION}'" >&2
  exit 1
fi

for cmd in curl tar rsync; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command not found: $cmd" >&2
    exit 1
  fi
done

save_dir="${HOME}/save"
install_dir="${HOME}/.local"
TAR="pandoc-${VERSION}-linux-amd64.tar.gz"
archive_path="${save_dir}/${TAR}"
url="https://github.com/jgm/pandoc/releases/download/${VERSION}/${TAR}"
tmp_archive=""

cleanup() {
  if [[ -n "$tmp_archive" && -f "$tmp_archive" ]]; then
    rm -f "$tmp_archive"
  fi
}
trap cleanup EXIT

mkdir -p "$save_dir"

if [[ ! -f "$archive_path" ]]; then
  if [[ "${DEBUG:-}" == "true" ]]; then
    echo "Obtaining binaries from ${url}"
  fi
  tmp_archive="$(mktemp "${save_dir}/.${TAR}.XXXXXX")"
  if ! curl -fsSL --connect-timeout 10 --max-time 120 --retry 3 -o "$tmp_archive" "$url"; then
    echo "Error: cannot retrieve ${url}. Check if version ${VERSION} is valid." >&2
    exit 1
  fi
  mv -f "$tmp_archive" "$archive_path"
  tmp_archive=""
fi

if [[ -n "${PANDOC_SHA256:-}" ]]; then
  if [[ ! "$PANDOC_SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "Error: PANDOC_SHA256 must be a 64-character hex SHA-256 digest." >&2
    exit 1
  fi
  if ! command -v sha256sum >/dev/null 2>&1; then
    echo "Error: sha256sum is required when PANDOC_SHA256 is set." >&2
    exit 1
  fi
  printf '%s  %s\n' "$PANDOC_SHA256" "$archive_path" | sha256sum -c -
fi

tar -xzf "$archive_path" -C "$save_dir"

extracted_dir="${save_dir}/pandoc-${VERSION}"
if [[ ! -d "$extracted_dir" ]]; then
  echo "Error: expected extracted directory not found: ${extracted_dir}" >&2
  exit 1
fi

mkdir -p "$install_dir"
rsync -a "${extracted_dir}/" "${install_dir}/"

echo "Installed pandoc ${VERSION} into ${install_dir} (ensure ${install_dir}/bin is on PATH)."
