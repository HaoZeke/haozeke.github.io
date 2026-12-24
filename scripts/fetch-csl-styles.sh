#!/bin/sh
# Check out one commit of the official CSL styles repository.
#
# The commit is the first word of setup/csl-styles.pin. The files land in
# setup/.csl-styles, which is gitignored. A later run that already has
# that commit does not use the network. This script does not delete files.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
pinfile=$root/setup/csl-styles.pin
dest=$root/setup/.csl-styles
url=https://github.com/citation-style-language/styles.git
pin=$(awk 'NF && $1 !~ /^#/ { print $1; exit }' "$pinfile")
case $pin in
  *[!0-9a-f]* | "")
    echo "fetch-csl-styles: pin is not a commit hash: ${pin:-empty}" >&2
    exit 1
    ;;
esac
if [ "${#pin}" -ne 40 ]; then
  echo "fetch-csl-styles: pin is not 40 hex characters: $pin" >&2
  exit 1
fi
if [ -f "$dest/apa.csl" ] && [ -d "$dest/dependent" ]; then
  have=$(git -C "$dest" rev-parse HEAD 2>/dev/null || true)
  if [ "$have" = "$pin" ]; then
    exit 0
  fi
fi
echo "fetch-csl-styles: checking out $pin" >&2
mkdir -p "$dest"
unset GIT_DIR GIT_WORK_TREE
export GIT_TERMINAL_PROMPT=0
if [ ! -d "$dest/.git" ]; then
  git init -q "$dest"
fi
if git -C "$dest" remote get-url origin >/dev/null 2>&1; then
  git -C "$dest" remote set-url origin "$url"
else
  git -C "$dest" remote add origin "$url"
fi
git -C "$dest" fetch --depth 1 origin "$pin"
git -C "$dest" checkout --detach FETCH_HEAD
have=$(git -C "$dest" rev-parse HEAD)
if [ "$have" != "$pin" ]; then
  echo "fetch-csl-styles: checkout is $have, not $pin" >&2
  exit 1
fi
if [ ! -f "$dest/apa.csl" ] || [ ! -d "$dest/dependent" ]; then
  echo "fetch-csl-styles: $pin is missing apa.csl or dependent/" >&2
  exit 1
fi
echo "fetch-csl-styles: $pin" >&2
