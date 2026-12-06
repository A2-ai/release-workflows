#!/bin/sh
# Checks what a binary printed for `--version`, read from standard input, against the release:
#
#   "$bin" --version | check-version.sh NAME
#
# CR characters are dropped first (Windows consoles end lines with CRLF); the output must then be exactly one line,
# with or without a final newline: an empty line before or after it fails.
# VERSION_CHECK says what that line must be. Every comparison is an exact string comparison, never a pattern:
#   name-version          "NAME VERSION"
#   name-version-commit   "NAME VERSION (COMMIT)", COMMIT being 7 to 40 lowercase hex digits that begin $GITHUB_SHA
#   version               "WORD VERSION", for tools that print a name other than the binary's (such as the package's)
#   none                  not checked (check-binaries.sh does not even run `--version`)
# VERSION is the release version from the plan job.
set -eu
set -f

name=$1
version=${VERSION:?VERSION is the release version}
mode=${VERSION_CHECK:?VERSION_CHECK says what --version must print}

nl='
'
# Read everything, keeping trailing newlines (a command substitution would drop them), then drop CRs and one final
# newline.
out=$(tr -d '\r'; echo x)
out=${out%x}
line=${out%"$nl"}
fail() {
    echo "FAIL  --version printed '$line': $*"
    exit 1
}

[ -n "$line" ] || fail "nothing"
case $line in *"$nl"*) fail "more than one line" ;; esac

case $mode in
name-version)
    [ "$line" = "$name $version" ] || fail "want '$name $version'"
    ;;
name-version-commit)
    sha=${GITHUB_SHA:?GITHUB_SHA is the commit being built}
    commit=${line#"$name $version ("}
    commit=${commit%")"}
    [ "$line" = "$name $version ($commit)" ] || fail "want '$name $version (COMMIT)'"
    case $commit in '' | *[!0123456789abcdef]*) fail "the commit '$commit' is not lowercase hex" ;; esac
    [ "${#commit}" -ge 7 ] && [ "${#commit}" -le 40 ] || fail "the commit '$commit' is not 7 to 40 hex digits"
    case $sha in "$commit"*) ;; *) fail "the commit '$commit' is not the one being built, $sha" ;; esac
    ;;
version)
    word=${line%% *}
    [ -n "$word" ] && [ "$line" = "$word $version" ] || fail "want 'WORD $version'"
    ;;
none)
    ;;
*)
    echo "FAIL  unknown VERSION_CHECK '$mode'"
    exit 1
    ;;
esac
echo "--version: $line"
