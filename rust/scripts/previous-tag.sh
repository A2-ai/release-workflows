#!/bin/sh
# Prints the tag of this tool's previous release, for release notes that start there, or nothing if there is none:
#
#   gh release list --exclude-drafts --json tagName --jq '.[].tagName' | previous-tag.sh PREFIX CURRENT_TAG
#
# Reads release tags, newest first, one per line, and prints the first that is PREFIX followed by a semantic version
# and is not CURRENT_TAG. With several tools released from one repository on different prefixes (v1.2.0 and
# server-v0.3.0), each tool's notes then start at its own previous release, not at the other tool's.
set -eu
set -f
prefix=$1
current=$2
while IFS= read -r tag || [ -n "$tag" ]; do
    [ "$tag" != "$current" ] || continue
    case $tag in "$prefix"*) ;; *) continue ;; esac
    version=${tag#"$prefix"}
    if printf '%s\n' "$version" \
        | grep -Eqx '(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?'; then
        printf '%s\n' "$tag"
        exit 0
    fi
done
