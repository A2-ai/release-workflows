#!/bin/sh
# Runs the calling repository's smoke script for one binary, if it has one:
#
#   run-smoke.sh NAME BINARY
#
# The script is $SMOKE_DIR/NAME.sh, run from the repository root (the current directory). The directory and the
# script must resolve, through any symbolic links, inside the repository and inside $SMOKE_DIR respectively. It runs
# under `sh` with the binary's absolute path as its only argument, in a new empty directory, with NAME, VERSION,
# TARGET and FIXTURES ($SMOKE_DIR/fixtures, which may not exist) in its environment. It passes by exiting 0. With no
# script, this fails if REQUIRE_SMOKE is true, and skips otherwise.
set -eu

name=$1
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"
bin=$(absolute "$2")
: "${SMOKE_DIR:?SMOKE_DIR is the directory of smoke scripts}" "${VERSION:?}" "${TARGET:?}"

resolve_smoke_dir || exit 1
script=$(smoke_script "$name") || exit 1
if [ -z "$script" ]; then
    if [ "${REQUIRE_SMOKE:-true}" = false ]; then
        echo "smoke: no $SMOKE_DIR/$name.sh; skipped, since require-smoke is false"
        exit 0
    fi
    echo "FAIL  smoke: no $SMOKE_DIR/$name.sh, and require-smoke is true"
    exit 1
fi

work=$(mktemp -d)
echo "smoke: $SMOKE_DIR/$name.sh $bin (in $work)"
status=0
(cd "$work" && NAME=$name VERSION=$VERSION TARGET=$TARGET FIXTURES=$SMOKE_ROOT/fixtures sh "$script" "$bin") || status=$?
if [ "$status" -ne 0 ]; then
    echo "FAIL  smoke: $name.sh exited $status"
    exit 1
fi
echo "smoke: $name.sh passed"
