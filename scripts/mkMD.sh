#!/usr/bin/env sh
#
# Usage: 1 is the file,
#        2 is the orgmode setup directory,
#        3 is the temporary directory
set -eu

if [ "$#" -lt 2 ]; then
    echo "Usage: $0 <org-file> <setup-dir> [tmp-dir]" >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
sh "$root/scripts/fetch-csl-styles.sh"

export OX_HUGO_INPUT_FILE="$1"
export OX_HUGO_SETUP_DIR="$2"
export OX_HUGO_TMP_DIR="${3:-}"

exec emacs --batch -Q \
    -l "$2/setup-ox-hugo.el" \
    --eval '(rg-export-file (getenv "OX_HUGO_INPUT_FILE"))'
