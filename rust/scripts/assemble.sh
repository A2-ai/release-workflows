#!/bin/sh
# Assembles the release from the build jobs' artifacts, as the assemble job downloaded them:
#
#   assemble.sh BUILD VERIFIED OUT
#
# BUILD holds one directory per build artifact, rust-release-build-TARGET (download-artifact without merging).
# VERIFIED holds one directory per verify artifact, rust-release-verified-TARGET, each holding verified.txt, the
# `sha256  ARCHIVE` lines of the archives that verify job ran. Fails, reporting every problem, unless:
# - BUILD holds exactly one artifact per planned target, and nothing else;
# - each holds exactly the archives planned for its target, as plain files, and no archive name appears twice;
# - VERIFIED holds exactly one record per verified (Linux) target, listing exactly that target's archives, and each
#   archive has exactly the digest its verify job recorded: what is published is what was run.
# Then copies the archives into OUT, which must be new or empty, and writes OUT/checksums.txt.
# Reads TARGETS and VERIFY_TARGETS (from the plan), and BINS, LAYOUT, ARCHIVE_NAME, VERSION for the archive names.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

build=$1
verified=$2
out=$3
TARGETS=$(words "${TARGETS:?TARGETS lists the planned targets}")
VERIFY_TARGETS=$(words "${VERIFY_TARGETS:-}")
BINS=$(words "${BINS:?BINS lists the binaries}")
: "${VERSION:?}" "${LAYOUT:?}"
ARCHIVE_NAME=${ARCHIVE_NAME:-${BINS%% *}}
failed=0
fail() {
    echo "::error::$*"
    failed=1
}

# Lists directory $1's entries, sorted, one per line; nothing if it does not exist.
entries() {
    # shellcheck disable=SC2012 # names are compared exactly; ls -A is portable to busybox
    [ ! -d "$1" ] || (cd "$1" && ls -A | sort)
}
# The archive names planned for target $1, sorted.
planned() {
    archives_for "$1" | while read -r _archive _; do echo "$_archive"; done | sort
}
# The artifact names for prefix $1 and targets $2, sorted.
artifact_names() {
    for _t in $2; do echo "$1$_t"; done | sort
}

got=$(entries "$build")
want=$(artifact_names rust-release-build- "$TARGETS")
[ "$got" = "$want" ] || fail "the build artifacts are '$(words "$got")', want '$(words "$want")'"
got=$(entries "$verified")
want=$(artifact_names rust-release-verified- "$VERIFY_TARGETS")
[ "$got" = "$want" ] || fail "the verify records are '$(words "$got")', want '$(words "$want")'"
mkdir -p "$out"
[ -z "$(entries "$out")" ] || fail "$out is not empty"
[ "$failed" -eq 0 ] || exit 1

seen=' '
all=''
for target in $TARGETS; do
    dir=$build/rust-release-build-$target
    want=$(planned "$target")
    got=$(entries "$dir")
    if [ "$got" != "$want" ]; then
        fail "rust-release-build-$target holds '$(words "$got")', want '$(words "$want")'"
        continue
    fi
    for archive in $want; do
        if [ ! -f "$dir/$archive" ] || [ -h "$dir/$archive" ]; then
            fail "$archive in rust-release-build-$target is not a plain file"
            continue
        fi
        case $seen in *" $archive "*) fail "$archive appears in more than one artifact"; continue ;; esac
        seen="$seen$archive "
        all="$all $archive"
        cp "$dir/$archive" "$out/$archive"
    done
done
[ "$failed" -eq 0 ] || exit 1

for target in $VERIFY_TARGETS; do
    record=$(absolute "$verified/rust-release-verified-$target/verified.txt")
    if [ ! -f "$record" ]; then
        fail "rust-release-verified-$target holds no verified.txt"
        continue
    fi
    want=$(planned "$target")
    got=$(awk '{print $2}' "$record" | sort)
    if [ "$got" != "$want" ]; then
        fail "the verify record for $target lists '$(words "$got")', want '$(words "$want")'"
        continue
    fi
    echo "== the archives of $target, against the digests its verify job recorded"
    (cd "$out" && sha256 -c "$record") || fail "an archive of $target is not the one its verify job ran"
done
[ "$failed" -eq 0 ] || exit 1

# shellcheck disable=SC2086 # checked archive names
all=$(printf '%s\n' $all | sort)
# shellcheck disable=SC2086 # checked archive names
(cd "$out" && sha256 $all >checksums.txt)
echo "== checksums.txt"
cat "$out/checksums.txt"
