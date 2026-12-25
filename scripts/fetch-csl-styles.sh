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
    styles_ready=1
  fi
fi
if [ "${styles_ready:-0}" != 1 ]; then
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
fi

# CSL locale files for the org-cite route. Org's citeproc otherwise
# knows only en-US, so a dependent style's locale would stay English.
locpinfile=$root/setup/csl-locales.pin
locdest=$root/setup/.csl-locales
locurl=https://github.com/citation-style-language/locales.git
locpin=$(awk 'NF && $1 !~ /^#/ { print $1; exit }' "$locpinfile")
case $locpin in
  *[!0-9a-f]* | "")
    echo "fetch-csl-styles: locales pin is not a commit hash: ${locpin:-empty}" >&2
    exit 1
    ;;
esac
if [ "${#locpin}" -ne 40 ]; then
  echo "fetch-csl-styles: locales pin is not 40 hex characters: $locpin" >&2
  exit 1
fi
if [ -f "$locdest/locales-en-US.xml" ]; then
  have=$(git -C "$locdest" rev-parse HEAD 2>/dev/null || true)
  if [ "$have" = "$locpin" ]; then
    exit 0
  fi
fi
echo "fetch-csl-styles: checking out locales $locpin" >&2
unset GIT_DIR GIT_WORK_TREE
export GIT_TERMINAL_PROMPT=0
mkdir -p "$locdest"
if [ ! -d "$locdest/.git" ]; then
  git init -q "$locdest"
fi
if git -C "$locdest" remote get-url origin >/dev/null 2>&1; then
  git -C "$locdest" remote set-url origin "$locurl"
else
  git -C "$locdest" remote add origin "$locurl"
fi
git -C "$locdest" fetch --depth 1 origin "$locpin"
git -C "$locdest" checkout --detach FETCH_HEAD
have=$(git -C "$locdest" rev-parse HEAD)
if [ "$have" != "$locpin" ]; then
  echo "fetch-csl-styles: locales checkout is $have, not $locpin" >&2
  exit 1
fi
if [ ! -f "$locdest/locales-en-US.xml" ]; then
  echo "fetch-csl-styles: $locpin is missing locales-en-US.xml" >&2
  exit 1
fi
echo "fetch-csl-styles: locales $locpin" >&2
