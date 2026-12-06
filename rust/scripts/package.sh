#!/bin/sh
# Packs the binaries of one target into the release's archives, then checks each archive by unpacking it again.
#
#   package.sh TARGET DIR OUT
#
# LAYOUT per-binary: one archive per binary, NAME-vVERSION-TARGET.tar.gz, holding just that binary.
# LAYOUT per-target: one archive, ARCHIVE_NAME-vVERSION-TARGET.tar.gz, holding every binary in BINS.
# On Windows the archives are .zip. Binaries sit at the top of the archive, with no directory. After packing, each
# archive is listed and unpacked into an empty directory; it must hold exactly its binaries, byte for byte.
# Timestamps, owners and permissions in the archive are whatever the build left: they are not normalized.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

target=$1
dir=$2
out=$3
BINS=$(words "${BINS:?BINS lists the binaries}")
: "${VERSION:?}" "${LAYOUT:?}"
ARCHIVE_NAME=${ARCHIVE_NAME:-${BINS%% *}}
[ -n "$BINS" ] || { echo "BINS is blank" >&2; exit 1; }
mkdir -p "$out"
# macOS tar would otherwise add AppleDouble (._NAME) entries for extended attributes.
export COPYFILE_DISABLE=1

case $target in
*-windows-*)
    # Windows' own tar (bsdtar) writes a zip when the name ends in .zip. Git Bash puts GNU tar first on the PATH,
    # which cannot, so this names Windows' one.
    tar=$(cygpath -u "$SYSTEMROOT")/System32/tar.exe
    ;;
*) tar=tar ;;
esac

archives_for "$target" | while read -r archive names; do
    files=
    for name in $names; do
        files="$files $(exe_name "$name" "$target")"
    done
    files=$(words "$files")
    path=$out/$archive
    # shellcheck disable=SC2086 # files is a list of checked names
    case $archive in
    *.zip) "$tar" -a -cf "$path" -C "$dir" $files ;;
    *) "$tar" -czf "$path" -C "$dir" $files ;;
    esac

    # shellcheck disable=SC2086 # files is a list of checked names
    want=$(printf '%s\n' $files | sort)
    case $archive in
    *.zip) listed=$("$tar" -tf "$path") ;;
    *) listed=$("$tar" -tzf "$path") ;;
    esac
    listed=$(printf '%s\n' "$listed" | tr -d '\r' | sort)
    if [ "$listed" != "$want" ]; then
        echo "FAIL  $archive should hold $(words "$want"), but lists: $(words "$listed")" >&2
        exit 1
    fi
    unpacked=$(mktemp -d)
    "$tar" -xf "$path" -C "$unpacked"
    # shellcheck disable=SC2012 # the names were checked; ls -A is portable to busybox
    got=$(cd "$unpacked" && ls -A | sort)
    if [ "$got" != "$want" ]; then
        echo "FAIL  $archive unpacks to $(words "$got"), want $(words "$want")" >&2
        exit 1
    fi
    for file in $files; do
        cmp "$dir/$file" "$unpacked/$file" || { echo "FAIL  $file in $archive differs from the build" >&2; exit 1; }
    done
    echo "$path: $files"
done
