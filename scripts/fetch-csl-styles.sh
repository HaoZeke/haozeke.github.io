#!/bin/sh
# Check out pinned CSL styles and locale files.
#
# The style commit is the first word of setup/csl-styles.pin. The files
# land in setup/.csl-styles. The locale commit is the first word of
# setup/csl-locales.pin. Those files land in setup/.csl-locales.
# Org's citeproc ships only en-US, and the export stops when the
# locale file it needs is missing. A later run whose checkout
# is already at its pin does not use the network. A tracked file that
# differs from that pin is put back from the pin.
# This script does not delete files.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
# git -C follows GIT_DIR when a caller exported it, and would then
# read this site repository instead of the checkout. A commit hook
# also gets GIT_INDEX_FILE, and a restore would then write the CSL
# files into the index of this site repository.
# GIT_COMMON_DIR, GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES,
# and the other repo-local git variables redirect object, graft, replace,
# shallow, or quarantine state to the caller's repository (for instance,
# GIT_QUARANTINE_PATH forbids ref updates during a fresh checkout).
# GIT_CONFIG, GIT_CONFIG_COUNT, and GIT_CONFIG_PARAMETERS stay so caller
# transport and protocol settings still apply.
unset \
  GIT_DIR \
  GIT_WORK_TREE \
  GIT_IMPLICIT_WORK_TREE \
  GIT_INDEX_FILE \
  GIT_COMMON_DIR \
  GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_QUARANTINE_PATH \
  GIT_GRAFT_FILE \
  GIT_SHALLOW_FILE \
  GIT_NO_REPLACE_OBJECTS \
  GIT_REPLACE_REF_BASE \
  GIT_PREFIX
export GIT_TERMINAL_PROMPT=0

# Leave the pin in $_pin. LABEL names it in errors.
pin_of() {
  file=$1
  label=$2
  _pin=$(awk 'NF && $1 !~ /^#/ { print $1; exit }' "$file")
  case $_pin in
    *[!0-9a-f]* | "")
      echo "fetch-csl-styles: $label pin is not a commit hash: ${_pin:-empty}" >&2
      exit 1
      ;;
  esac
  if [ "${#_pin}" -ne 40 ]; then
    echo "fetch-csl-styles: $label pin is not 40 hex characters: $_pin" >&2
    exit 1
  fi
}

have_pin() {
  dest=$1
  pin=$2
  if [ ! -d "$dest/.git" ]; then
    return 1
  fi
  have=$(git -C "$dest" rev-parse HEAD 2>/dev/null || true)
  [ "$have" = "$pin" ]
}

restore_cached() {
  dest=$1
  label=$2
  dirty=$(git -C "$dest" status --porcelain --untracked-files=no)
  if [ -n "$dirty" ]; then
    echo "fetch-csl-styles: restoring $label files from the pin" >&2
    git -C "$dest" checkout --force HEAD -- .
    dirty=$(git -C "$dest" status --porcelain --untracked-files=no)
    if [ -n "$dirty" ]; then
      echo "fetch-csl-styles: $label checkout still differs from its pin" >&2
      exit 1
    fi
  fi
}

checkout() {
  dest=$1
  url=$2
  pin=$3
  label=$4
  echo "fetch-csl-styles: checking out $label $pin" >&2
  mkdir -p "$dest"
  if [ ! -d "$dest/.git" ]; then
    git init -q "$dest"
  fi
  if git -C "$dest" remote get-url origin >/dev/null 2>&1; then
    git -C "$dest" remote set-url origin "$url"
  else
    git -C "$dest" remote add origin "$url"
  fi
  git -C "$dest" fetch --depth 1 origin "$pin"
  # Discard local edits so the worktree matches the fetched pin.
  git -C "$dest" checkout --force --detach FETCH_HEAD
  have=$(git -C "$dest" rev-parse HEAD)
  if [ "$have" != "$pin" ]; then
    echo "fetch-csl-styles: $label checkout is $have, not $pin" >&2
    exit 1
  fi
  echo "fetch-csl-styles: $label $pin" >&2
}

pin_of "$root/setup/csl-styles.pin" styles
styles_pin=$_pin
styles=$root/setup/.csl-styles
if have_pin "$styles" "$styles_pin"; then
  restore_cached "$styles" styles
else
  checkout "$styles" https://github.com/citation-style-language/styles.git \
    "$styles_pin" styles
fi
if [ ! -f "$styles/apa.csl" ] || [ ! -d "$styles/dependent" ]; then
  echo "fetch-csl-styles: $styles_pin is missing apa.csl or dependent/" >&2
  exit 1
fi

pin_of "$root/setup/csl-locales.pin" locales
locales_pin=$_pin
locales=$root/setup/.csl-locales
if have_pin "$locales" "$locales_pin"; then
  restore_cached "$locales" locales
else
  checkout "$locales" https://github.com/citation-style-language/locales.git \
    "$locales_pin" locales
fi
if [ ! -f "$locales/locales-en-US.xml" ] \
  || [ ! -f "$locales/locales-de-DE.xml" ]; then
  echo "fetch-csl-styles: $locales_pin is missing locales-en-US.xml or locales-de-DE.xml" >&2
  exit 1
fi
