#!/bin/sh
# Assembles the release from the build jobs' artifacts, as the assemble job downloaded them:
#
#   assemble.sh BUILD VERIFIED OUT
#
# BUILD holds one directory per build artifact, rust-release-build-TARGET (download-artifact without merging).
# VERIFIED holds one directory per verify artifact, rust-release-verified-TARGET, each holding verified.txt, the
# `sha256  ARCHIVE` lines of the archives that verify job ran. download-artifact puts each artifact in a directory of
# its own only when its pattern matched more than one; when exactly one is planned, its files may be in BUILD (or
# VERIFIED) itself, and that is accepted. Fails, reporting every problem, unless:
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
# Checks directory $1 holds exactly the artifacts named by prefix $2 and targets $3. Sets ONE to "yes" if just one
# was planned and its files are in $1 itself (download-artifact's layout for a single match).
check_artifacts() { # dir prefix targets label
    ONE=no
    _want=$(artifact_names "$2" "$3")
    _got=$(entries "$1")
    # shellcheck disable=SC2086 # checked names
    set -- "$1" "$2" "$3" "$4" $3
    if [ "$#" -eq 5 ] && [ -n "$_got" ] && [ "$_got" != "$_want" ]; then
        ONE=yes
    elif [ "$_got" != "$_want" ]; then
        fail "the $4 are '$(words "$_got")', want '$(words "$_want")'"
    fi
}
# The directory holding the artifact $2 under $1, given check_artifacts' ONE for $1.
artifact_dir() { # dir name one
    if [ "$3" = yes ]; then echo "$1"; else echo "$1/$2"; fi
}

check_artifacts "$build" rust-release-build- "$TARGETS" "build artifacts"
build_one=$ONE
check_artifacts "$verified" rust-release-verified- "$VERIFY_TARGETS" "verify records"
verified_one=$ONE
mkdir -p "$out"
[ -z "$(entries "$out")" ] || fail "$out is not empty"
[ "$failed" -eq 0 ] || exit 1

seen=' '
all=''
for target in $TARGETS; do
    dir=$(artifact_dir "$build" "rust-release-build-$target" "$build_one")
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
    record=$(absolute "$(artifact_dir "$verified" "rust-release-verified-$target" "$verified_one")/verified.txt")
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
