#!/bin/sh
# Runs each Linux archive of one target, as the build uploaded it, in a clean image (IMAGE) with no build tools.
#
#   verify-archives.sh TARGET IMAGE DIST
#
# Each archive the release must hold for TARGET is unpacked into a directory of its own and must hold exactly its
# binaries. Each binary then runs in IMAGE, from that directory mounted read-only: its `--version` is checked as on the
# build machine (check-version.sh), and its smoke script runs there too, with the smoke directory mounted read-only
# and a new empty working directory. Reads BINS, LAYOUT, ARCHIVE_NAME, VERSION, VERSION_CHECK, GITHUB_SHA, SMOKE_DIR
# and REQUIRE_SMOKE.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

target=$1
image=$2
dist=$3
BINS=$(words "${BINS:?BINS lists the binaries}")
: "${VERSION:?}" "${VERSION_CHECK:?}" "${LAYOUT:?}" "${SMOKE_DIR:?}"
ARCHIVE_NAME=${ARCHIVE_NAME:-${BINS%% *}}
smoke_dir=$(absolute "$SMOKE_DIR")
failed=0

docker pull --quiet "$image" >/dev/null
echo "image: $image = $(docker image inspect --format '{{index .RepoDigests 0}}' "$image")"

archives=$(archives_for "$target")
while read -r archive names; do
    echo "== $archive"
    path=$dist/$archive
    [ -f "$path" ] || { echo "FAIL  missing"; failed=1; continue; }
    unpacked=$(mktemp -d)
    tar -xzf "$path" -C "$unpacked"
    # shellcheck disable=SC2012 # the names were checked; ls -A is portable to busybox
    got=$(cd "$unpacked" && ls -A | sort)
    # shellcheck disable=SC2086 # names is a list of checked names
    want=$(printf '%s\n' $names | sort)
    [ "$got" = "$want" ] || { echo "FAIL  holds '$(words "$got")', want '$(words "$want")'"; failed=1; continue; }

    for name in $names; do
        if [ "$VERSION_CHECK" != none ]; then
            if out=$(docker run --rm -v "$unpacked:/w:ro" "$image" "/w/$name" --version); then
                printf '%s\n' "$out" | sh "$scripts/check-version.sh" "$name" || failed=1
            else
                echo "FAIL  $name --version exited with an error in $image"
                failed=1
            fi
        fi

        if [ ! -f "$smoke_dir/$name.sh" ]; then
            if [ "${REQUIRE_SMOKE:-true}" = false ]; then
                echo "smoke: no $SMOKE_DIR/$name.sh; skipped, since require-smoke is false"
            else
                echo "FAIL  smoke: no $SMOKE_DIR/$name.sh, and require-smoke is true"
                failed=1
            fi
            continue
        fi
        work=$(mktemp -d)
        echo "smoke: $SMOKE_DIR/$name.sh /w/$name in $image"
        if docker run --rm -v "$unpacked:/w:ro" -v "$smoke_dir:/smoke:ro" -v "$work:/work" -w /work \
            -e NAME="$name" -e VERSION="$VERSION" -e TARGET="$target" -e FIXTURES=/smoke/fixtures \
            "$image" sh "/smoke/$name.sh" "/w/$name"; then
            echo "smoke: $name.sh passed in $image"
        else
            echo "FAIL  smoke: $name.sh failed in $image"
            failed=1
        fi
    done
done <<END
$archives
END

exit $failed
