#!/bin/sh
# Tests for the Rust release scripts that need no Rust build: input validation and planning, the --version check,
# the smoke hook, and packaging. Run from anywhere: `sh rust/tests/run.sh`. Needs tar, gzip, cmp, grep, sort,
# readlink.
#
# RELEASE_SH names the shell that runs the helper scripts, including the ones they run themselves (default sh), so
# `RELEASE_SH=bash sh rust/tests/run.sh` runs every helper under bash. Smoke scripts always run under sh, as in
# a release.
#
# Not covered here: build.sh, check-binaries.sh, build-in-alpine.sh and verify-archives.sh need real binaries, a
# toolchain or docker; the example repository's release runs cover them.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scripts=$here/../scripts
RELEASE_SH=${RELEASE_SH:-sh}
export RELEASE_SH
echo "helpers run under: $RELEASE_SH"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
passed=0
failed=0
nl='
'

ok() { passed=$((passed + 1)); echo "ok    $1"; }
bad() { failed=$((failed + 1)); echo "FAIL  $1"; }

# expect_pass NAME CMD...: CMD must exit 0. expect_fail NAME PATTERN CMD...: CMD must fail, printing PATTERN.
expect_pass() {
    name=$1; shift
    if out=$("$@" 2>&1); then ok "$name"; else bad "$name: exited non-zero"; printf '%s\n' "$out" | sed 's/^/      /'; fi
}
expect_fail() {
    name=$1; pattern=$2; shift 2
    if out=$("$@" 2>&1); then
        bad "$name: passed, want a failure"; printf '%s\n' "$out" | sed 's/^/      /'
    elif printf '%s\n' "$out" | grep -qF -- "$pattern"; then
        ok "$name"
    else
        bad "$name: failed without '$pattern'"; printf '%s\n' "$out" | sed 's/^/      /'
    fi
}

# --- plan.sh ---
# A caller repository with a smoke script for each of the binaries a and b, and a directory outside it.
repo=$tmp/repo
mkdir -p "$repo/.github/release/smoke" "$tmp/outside"
printf 'exit 0\n' >"$repo/.github/release/smoke/a.sh"
printf 'exit 0\n' >"$repo/.github/release/smoke/b.sh"
printf 'exit 0\n' >"$tmp/outside/a.sh"
plan() {
    (cd "$repo" && env -u GITHUB_OUTPUT VERSION=1.2.3 BINS="a b" \
        TARGETS="x86_64-unknown-linux-gnu x86_64-pc-windows-msvc" LAYOUT=per-binary ARCHIVE_NAME= \
        VERSION_CHECK=name-version RUST_TOOLCHAIN=1.99.1 MACOS_MIN=11.0 CARGO_ARGS= DNF_PACKAGES= APK_PACKAGES= \
        BREW_PACKAGES= EXTRA_SYSTEM_DLLS= SMOKE_DIR=.github/release/smoke REQUIRE_SMOKE=true \
        GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main "$@" "$RELEASE_SH" "$scripts/plan.sh")
}
expect_pass "plan: defaults" plan
out=$(plan 2>/dev/null)
case $out in
*"assets=a-v1.2.3-x86_64-pc-windows-msvc.zip a-v1.2.3-x86_64-unknown-linux-gnu.tar.gz b-v1.2.3-x86_64-pc-windows-msvc.zip b-v1.2.3-x86_64-unknown-linux-gnu.tar.gz"*)
    ok "plan: per-binary assets" ;;
*) bad "plan: per-binary assets: $out" ;;
esac
case $out in
*'linux_gnu=[{"target":"x86_64-unknown-linux-gnu","runner":"ubuntu-latest","image":"almalinux:8","glibc_max":"2.28"}]'*'linux_musl=[]'*'macos=[]'*'windows=[{"target":"x86_64-pc-windows-msvc","runner":"windows-latest"}]'*'verify=[{"target":"x86_64-unknown-linux-gnu","runner":"ubuntu-latest","image":"almalinux:8"}]'*)
    ok "plan: matrices hold only the selected targets" ;;
*) bad "plan: matrices: $out" ;;
esac
out=$(plan LAYOUT=per-target TARGETS="aarch64-apple-darwin x86_64-apple-darwin" 2>/dev/null)
case $out in
*"archive_name=a"*"macos=["*"macos-latest"*"macos-15-intel"*"assets=a-v1.2.3-aarch64-apple-darwin.tar.gz a-v1.2.3-x86_64-apple-darwin.tar.gz"*)
    ok "plan: per-target assets, named after the first binary" ;;
*) bad "plan: per-target assets: $out" ;;
esac
out=$(plan LAYOUT=per-target ARCHIVE_NAME=bundle TARGETS=x86_64-unknown-linux-musl 2>/dev/null)
case $out in *"assets=bundle-v1.2.3-x86_64-unknown-linux-musl.tar.gz"*) ok "plan: archive-name" ;; *) bad "plan: archive-name: $out" ;; esac
out=$(plan BINS="  a
	b  " TARGETS="x86_64-unknown-linux-gnu
" 2>/dev/null)
case $out in *"bins=a b"*"targets=x86_64-unknown-linux-gnu"*) ok "plan: whitespace and newlines in lists" ;; *) bad "plan: whitespace: $out" ;; esac
out=$(plan BINS="$(printf 'a\r\nb\r\n')" 2>/dev/null)
case $out in *"bins=a b"*) ok "plan: CRLF in lists" ;; *) bad "plan: CRLF: $out" ;; esac

expect_fail "plan: blank bins" "bins is blank" plan BINS="   "
expect_fail "plan: duplicate bin" "'a' appears twice in bins" plan BINS="a b a"
expect_fail "plan: invalid bin" "'a*' in bins is not a valid binary name" plan BINS="a*"
expect_fail "plan: bin with a slash" "is not a valid binary name" plan BINS="../a"
expect_fail "plan: blank targets" "targets is blank" plan TARGETS=""
expect_fail "plan: unknown target" "'riscv64gc-unknown-linux-gnu' is not a supported target" plan TARGETS="riscv64gc-unknown-linux-gnu"
expect_fail "plan: duplicate target" "appears twice in targets" plan TARGETS="aarch64-apple-darwin aarch64-apple-darwin"
expect_fail "plan: bad layout" "layout is 'bundle'" plan LAYOUT=bundle
expect_fail "plan: archive-name with per-binary" "archive-name is set, but layout is per-binary" plan ARCHIVE_NAME=x
expect_fail "plan: bad version-check" "version-check is 'exact'" plan VERSION_CHECK=exact
expect_fail "plan: not semver" "is not a semantic version" plan VERSION=1.2
expect_fail "plan: version with a glob" "is not a semantic version" plan VERSION="1.2.*"
expect_fail "plan: tag mismatch" "the tag is v1.2.4 but the version is 1.2.3" plan GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v1.2.4
expect_pass "plan: tag match" plan GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v1.2.3
expect_pass "plan: tag match with a tag prefix" plan TAG_PREFIX=server-v GITHUB_REF_TYPE=tag GITHUB_REF_NAME=server-v1.2.3
expect_fail "plan: a plain v tag with a tag prefix" "the tag must be server-v1.2.3" \
    plan TAG_PREFIX=server-v GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v1.2.3
expect_fail "plan: another tool's tag" "the tag must be v1.2.3" plan GITHUB_REF_TYPE=tag GITHUB_REF_NAME=server-v1.2.3
expect_pass "plan: a tag prefix on a branch" plan TAG_PREFIX=server-v
# shellcheck disable=SC2016 # a literal $(id), which must be refused, not run
for prefix in "" "-v" "1v" "a v" 'v$(id)' "v/"; do
    expect_fail "plan: tag prefix '$prefix' refused" "tag-prefix '$prefix' must start with a letter" plan TAG_PREFIX="$prefix"
done

# --- previous-tag.sh ---
# shellcheck disable=SC2086 # $1 is a space-separated list of tags, one per line on stdin
previous() { printf '%s\n' $1 | "$RELEASE_SH" "$scripts/previous-tag.sh" "$2" "$3"; }
check_previous() {
    name=$1 want=$2; shift 2
    if got=$(previous "$@" 2>&1) && [ "$got" = "$want" ]; then ok "previous-tag: $name"; else bad "previous-tag: $name: got '$got', want '$want'"; fi
}
tags="server-v0.3.0 v1.2.0 server-v0.2.0 v1.1.0 v1.1.0-rc.1 server-v0.1.0"
check_previous "main tool skips the other tool's newer release" v1.2.0 "$tags" v v1.3.0
check_previous "the other tool skips the main tool's releases" server-v0.3.0 "$tags" server-v server-v0.4.0
check_previous "the current tag is skipped" server-v0.2.0 "$tags" server-v server-v0.3.0
check_previous "pre-releases count" v1.1.0-rc.1 "v1.1.0-rc.1 v1.0.0" v v1.1.0
check_previous "a longer prefix that starts the same way is another tool" "" "servers-v1.0.0 server-vnext" server-v server-v0.4.0
check_previous "tags that are not prefix + version are skipped" v1.0.0 "vnext v1 v1.2 latest v1.0.0" v v2.0.0
check_previous "no earlier release" "" "" v v1.0.0
check_previous "no release of this tool yet" "" "v1.2.0 v1.1.0" server-v server-v0.1.0
expect_pass "plan: pre-release version" plan VERSION=1.2.3-rc.1+build-7
expect_fail "plan: quote in cargo-args" "cargo-args holds characters" plan CARGO_ARGS="--features 'a b'"
expect_fail "plan: glob in cargo-args" "cargo-args holds characters" plan CARGO_ARGS="-p *"
expect_pass "plan: cargo-args" plan CARGO_ARGS="-p dvs-cli --features cli,extra"
expect_fail "plan: semicolon in dnf-packages" "dnf-packages holds characters" plan DNF_PACKAGES="perl; rm -rf /"
expect_fail "plan: bad dll" "does not end in .dll" plan EXTRA_SYSTEM_DLLS="foo.exe"
expect_fail "plan: absolute smoke-dir" "must be a path inside the repository" plan SMOKE_DIR=/etc
expect_fail "plan: smoke-dir outside" "must be a path inside the repository" plan SMOKE_DIR=a/../../b
expect_fail "plan: bad toolchain" "is not a toolchain name" plan RUST_TOOLCHAIN="1.99; x"
expect_fail "plan: bad macos-min" "is not a version such as 11.0" plan MACOS_MIN=eleven
expect_fail "plan: reports every problem" "3 problem(s)" plan BINS="" TARGETS="" LAYOUT=x
expect_fail "plan: an option in dnf-packages" "dnf-packages: '--nogpgcheck' looks like an option" plan DNF_PACKAGES="perl --nogpgcheck"
expect_fail "plan: an option in apk-packages" "apk-packages: '-X' looks like an option" plan APK_PACKAGES="-X"
expect_fail "plan: an option in brew-packages" "brew-packages: '--HEAD' looks like an option" plan BREW_PACKAGES="--HEAD cmake"
out=$(plan CARGO_ARGS="$(printf -- '--features\r\ncli\t-p x')" DNF_PACKAGES="$(printf 'perl\r\ncmake')" \
    APK_PACKAGES="$(printf ' a\tb ')" BREW_PACKAGES="$(printf 'x\r\n')" EXTRA_SYSTEM_DLLS="$(printf 'a.dll\r\nb.dll')" 2>/dev/null)
case $out in
*"cargo_args=--features cli -p x$nl"*"dnf_packages=perl cmake$nl"*"apk_packages=a b$nl"*"brew_packages=x$nl"*"extra_system_dlls=a.dll b.dll$nl"*)
    ok "plan: lists are written out normalized" ;;
*) bad "plan: normalized lists: $out" ;;
esac
case $(plan 2>/dev/null) in *"prerelease=false"*) ok "plan: a release" ;; *) bad "plan: a release" ;; esac
case $(plan VERSION=1.2.3-rc.1 2>/dev/null) in *"prerelease=true"*) ok "plan: a pre-release" ;; *) bad "plan: a pre-release" ;; esac
case $(plan VERSION=1.2.3+build-7 2>/dev/null) in *"prerelease=false"*) ok "plan: a hyphen in build metadata is not a pre-release" ;; *) bad "plan: build metadata" ;; esac
out=$(plan TARGETS="x86_64-unknown-linux-gnu x86_64-unknown-linux-musl aarch64-apple-darwin" 2>/dev/null)
case $out in
*"verify_targets=x86_64-unknown-linux-gnu x86_64-unknown-linux-musl$nl"*"build_pattern=rust-release-build-{x86_64-unknown-linux-gnu,x86_64-unknown-linux-musl,aarch64-apple-darwin}$nl"*"verified_pattern=rust-release-verified-{x86_64-unknown-linux-gnu,x86_64-unknown-linux-musl}"*)
    ok "plan: artifact patterns name exactly the planned artifacts" ;;
*) bad "plan: artifact patterns: $out" ;;
esac
out=$(plan TARGETS=aarch64-apple-darwin 2>/dev/null)
case $out in
*"verify_targets=$nl"*"build_pattern=rust-release-build-aarch64-apple-darwin$nl"*"verified_pattern="*) ok "plan: one target, no verify" ;;
*) bad "plan: one target: $out" ;;
esac

# smoke-dir and smoke scripts must resolve inside the repository.
expect_fail "plan: a missing smoke script" ".github/release/smoke/c.sh does not exist" plan BINS="a c"
expect_pass "plan: a missing smoke script, not required" plan BINS="a c" REQUIRE_SMOKE=false
expect_fail "plan: no smoke directory" "nonexistent/a.sh does not exist" plan SMOKE_DIR=nonexistent
expect_pass "plan: no smoke directory, not required" plan SMOKE_DIR=nonexistent REQUIRE_SMOKE=false
expect_fail "plan: bad require-smoke" "require-smoke is 'yes'" plan REQUIRE_SMOKE=yes
ln -s "$tmp/outside" "$repo/escape"
expect_fail "plan: smoke-dir is a symlink out of the repository" "outside the repository" plan SMOKE_DIR=escape REQUIRE_SMOKE=false
mkdir -p "$repo/linked"
ln -s "$tmp/outside/a.sh" "$repo/linked/a.sh"
expect_fail "plan: a smoke script that is a symlink out of the repository" "resolves to $(cd -P "$tmp/outside" && pwd -P)/a.sh, outside linked" plan SMOKE_DIR=linked BINS=a
mkdir -p "$repo/inner"
printf 'exit 0\n' >"$repo/inner/real.sh"
ln -s real.sh "$repo/inner/a.sh"
expect_pass "plan: a smoke script that is a symlink inside the smoke directory" plan SMOKE_DIR=inner BINS=a
mkdir -p "$repo/inner/sub"
printf 'exit 0\n' >"$repo/inner/sub/b.sh"
ln -s sub/b.sh "$repo/inner/b.sh"
expect_pass "plan: a smoke script linked into a subdirectory" plan SMOKE_DIR=inner BINS="a b"
ln -s ../.github/release/smoke/a.sh "$repo/linked/b.sh"
expect_fail "plan: a smoke script linked elsewhere in the repository" "outside linked" plan SMOKE_DIR=linked BINS=b

# --- check-version.sh ---
sha=0123456789abcdef0123456789abcdef01234567
cv() { # mode output
    printf '%s' "$2" | VERSION=1.2.3 VERSION_CHECK=$1 GITHUB_SHA=$sha "$RELEASE_SH" "$scripts/check-version.sh" tool
}
expect_pass "version: name-version" cv name-version "tool 1.2.3"
expect_pass "version: trailing CRLF" cv name-version "$(printf 'tool 1.2.3\r\n')"
expect_fail "version: wrong version" "want 'tool 1.2.3'" cv name-version "tool 1.2.4"
expect_fail "version: wrong name" "want 'tool 1.2.3'" cv name-version "other 1.2.3"
expect_fail "version: two lines" "more than one line" cv name-version "$(printf 'tool 1.2.3\nmore')"
expect_pass "version: a final newline" cv name-version "tool 1.2.3$nl"
expect_fail "version: a blank line after" "more than one line" cv name-version "tool 1.2.3$nl$nl"
expect_fail "version: a blank line before" "more than one line" cv name-version "${nl}tool 1.2.3"
expect_fail "version: empty" "nothing" cv name-version ""
expect_fail "version: extra text" "want 'tool 1.2.3'" cv name-version "tool 1.2.3 (0123456)"
expect_fail "version: glob is not a pattern" "want 'tool 1.2.3'" cv name-version "tool 1.2.*"
expect_pass "version: commit, 7 digits" cv name-version-commit "tool 1.2.3 (0123456)"
expect_pass "version: commit, 40 digits" cv name-version-commit "tool 1.2.3 ($sha)"
expect_fail "version: other commit" "is not the one being built" cv name-version-commit "tool 1.2.3 (abcdef0)"
expect_fail "version: short commit" "not 7 to 40" cv name-version-commit "tool 1.2.3 (012345)"
expect_fail "version: upper-case commit" "not lowercase hex" cv name-version-commit "tool 1.2.3 (0123456A)"
expect_fail "version: commit missing" "want 'tool 1.2.3 (COMMIT)'" cv name-version-commit "tool 1.2.3"
expect_fail "version: commit with spaces" "want 'tool 1.2.3 (COMMIT)'" cv name-version-commit "tool 1.2.3  (0123456)"
expect_pass "version: any word" cv version "tool-cli 1.2.3"
expect_fail "version: any word, wrong version" "want 'WORD 1.2.3'" cv version "tool-cli 1.2.30"
expect_fail "version: any word, three words" "want 'WORD 1.2.3'" cv version "tool cli 1.2.3"
expect_pass "version: none" cv none "anything at all"

# --- run-smoke.sh ---
# Run from $sm, the repository root here; $tmp/outside is outside it.
sm=$tmp/sm
mkdir -p "$sm/smoke/fixtures" "$sm/bin"
printf '#!/bin/sh\necho "tool 1.2.3"\n' >"$sm/bin/tool"
chmod +x "$sm/bin/tool"
cat >"$sm/smoke/tool.sh" <<'SMOKE'
set -eu
[ "$("$1" --version)" = "$NAME $VERSION" ]
[ -z "$(ls -A)" ]
[ -d "$FIXTURES" ]
[ "$TARGET" = x86_64-unknown-linux-gnu ]
case $1 in /*) ;; *) exit 9 ;; esac
SMOKE
printf 'exit 3\n' >"$sm/smoke/broken.sh"
smoke() { # name binary [env...]
    n=$1 b=$2; shift 2
    (cd "$sm" && env SMOKE_DIR=smoke VERSION=1.2.3 TARGET=x86_64-unknown-linux-gnu "$@" "$RELEASE_SH" "$scripts/run-smoke.sh" "$n" "$b")
}
expect_pass "smoke: passes, with the documented environment" smoke tool bin/tool
expect_fail "smoke: a failing script fails" "broken.sh exited 3" smoke broken bin/tool
expect_fail "smoke: a missing script fails by default" "no smoke/absent.sh, and require-smoke is true" smoke absent bin/tool
expect_pass "smoke: a missing script is skipped when not required" smoke absent bin/tool REQUIRE_SMOKE=false
ln -s "$tmp/outside" "$sm/smoke-escape"
expect_fail "smoke: a smoke directory linked out of the repository" "outside the repository" smoke a bin/tool SMOKE_DIR=smoke-escape
ln -s "$tmp/outside/a.sh" "$sm/smoke/escaped.sh"
expect_fail "smoke: a smoke script linked out of the smoke directory" "outside smoke" smoke escaped bin/tool

# --- package.sh ---
mkdir -p "$tmp/rel"
printf 'one' >"$tmp/rel/a"
printf 'two' >"$tmp/rel/b"
chmod +x "$tmp/rel/a" "$tmp/rel/b"
pkg() { (cd "$tmp" && env BINS="a b" VERSION=1.2.3 "$@" "$RELEASE_SH" "$scripts/package.sh" x86_64-unknown-linux-gnu rel "dist-$LAYOUT_NAME"); }
LAYOUT_NAME=pb expect_pass "package: per-binary" pkg LAYOUT=per-binary
# check NAME GOT WANT
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', want '$3'"; fi; }
# shellcheck disable=SC2012 # names this test chose
check "package: per-binary names" "$(cd "$tmp/dist-pb" && ls | tr '\n' ' ')" \
    "a-v1.2.3-x86_64-unknown-linux-gnu.tar.gz b-v1.2.3-x86_64-unknown-linux-gnu.tar.gz "
check "package: per-binary holds one binary" "$(tar -tzf "$tmp/dist-pb/b-v1.2.3-x86_64-unknown-linux-gnu.tar.gz")" b
LAYOUT_NAME=pt expect_pass "package: per-target" pkg LAYOUT=per-target ARCHIVE_NAME=bundle
check "package: per-target holds every binary" \
    "$(tar -tzf "$tmp/dist-pt/bundle-v1.2.3-x86_64-unknown-linux-gnu.tar.gz" | sort | tr '\n' ' ')" "a b "
LAYOUT_NAME=missing expect_fail "package: a missing binary fails" "" pkg LAYOUT=per-binary BINS="a c"

# --- assemble.sh ---
# Artifacts as download-artifact writes them: one directory per artifact. Targets: gnu (verified) and windows.
gnu=x86_64-unknown-linux-gnu
win=x86_64-pc-windows-msvc
fresh() { # a correct set of artifacts in $tmp/as
    rm -rf "$tmp/as"
    mkdir -p "$tmp/as/build/rust-release-build-$gnu" "$tmp/as/build/rust-release-build-$win" \
        "$tmp/as/verified/rust-release-verified-$gnu"
    for n in a b; do
        printf '%s-gnu' "$n" >"$tmp/as/build/rust-release-build-$gnu/$n-v1.2.3-$gnu.tar.gz"
        printf '%s-win' "$n" >"$tmp/as/build/rust-release-build-$win/$n-v1.2.3-$win.zip"
    done
    (cd "$tmp/as/build/rust-release-build-$gnu" && sha256 a-v1.2.3-$gnu.tar.gz b-v1.2.3-$gnu.tar.gz) \
        >"$tmp/as/verified/rust-release-verified-$gnu/verified.txt"
}
# shellcheck source=../scripts/lib.sh
. "$scripts/lib.sh"
assemble() {
    (cd "$tmp/as" && env BINS="a b" VERSION=1.2.3 LAYOUT=per-binary TARGETS="$gnu $win" VERIFY_TARGETS="$gnu" "$@" \
        "$RELEASE_SH" "$scripts/assemble.sh" build verified dist)
}
fresh
expect_pass "assemble: the planned artifacts" assemble
# shellcheck disable=SC2012 # names this test chose
check "assemble: dist holds the archives and checksums" "$(cd "$tmp/as/dist" && ls | tr '\n' ' ')" \
    "a-v1.2.3-$win.zip a-v1.2.3-$gnu.tar.gz b-v1.2.3-$win.zip b-v1.2.3-$gnu.tar.gz checksums.txt "
check "assemble: checksums.txt" "$(cd "$tmp/as/dist" && sha256 -c checksums.txt | grep -c ': OK$')" 4
fresh; rm "$tmp/as/build/rust-release-build-$win/b-v1.2.3-$win.zip"
expect_fail "assemble: a missing archive" "rust-release-build-$win holds 'a-v1.2.3-$win.zip', want 'a-v1.2.3-$win.zip b-v1.2.3-$win.zip'" assemble
fresh; rm -r "$tmp/as/build/rust-release-build-$win"
expect_fail "assemble: a missing artifact" "the build artifacts are 'rust-release-build-$gnu', want" assemble
fresh; mkdir "$tmp/as/build/rust-release-build-extra"
expect_fail "assemble: an unplanned artifact" "the build artifacts are" assemble
fresh; printf x >"$tmp/as/build/rust-release-build-$win/extra.zip"
expect_fail "assemble: an extra file" "rust-release-build-$win holds" assemble
fresh; printf 'other bytes' >"$tmp/as/build/rust-release-build-$gnu/a-v1.2.3-$gnu.tar.gz"
expect_fail "assemble: bytes other than the verified ones" "an archive of $gnu is not the one its verify job ran" assemble
fresh; rm -r "$tmp/as/verified/rust-release-verified-$gnu"
expect_fail "assemble: a missing verify record" "the verify records are '', want 'rust-release-verified-$gnu'" assemble
fresh; sed -i.bak '2d' "$tmp/as/verified/rust-release-verified-$gnu/verified.txt"; rm -f "$tmp/as/verified/rust-release-verified-$gnu/verified.txt.bak"
expect_fail "assemble: a verify record missing an archive" "the verify record for $gnu lists" assemble
fresh; rm "$tmp/as/build/rust-release-build-$win/a-v1.2.3-$win.zip"
ln -s b-v1.2.3-$win.zip "$tmp/as/build/rust-release-build-$win/a-v1.2.3-$win.zip"
expect_fail "assemble: a symbolic link" "is not a plain file" assemble
fresh; mkdir -p "$tmp/as/dist"; printf x >"$tmp/as/dist/stale"
expect_fail "assemble: a dist that is not empty" "dist is not empty" assemble
fresh; rm -r "$tmp/as/build/rust-release-build-$win" "$tmp/as/verified" "$tmp/as/build/rust-release-build-$gnu/b-v1.2.3-$gnu.tar.gz"
expect_pass "assemble: gnu only, per-target, nothing verified" assemble LAYOUT=per-target TARGETS=$gnu VERIFY_TARGETS= ARCHIVE_NAME=a

# One planned target: download-artifact puts a single matched artifact's files straight into the path.
flat() { # gnu only, its build and verify artifacts unpacked flat
    fresh
    rm -r "$tmp/as/build/rust-release-build-$win"
    mv "$tmp/as/build/rust-release-build-$gnu" "$tmp/as/b" && rm -r "$tmp/as/build" && mv "$tmp/as/b" "$tmp/as/build"
    mv "$tmp/as/verified/rust-release-verified-$gnu" "$tmp/as/v" && rm -r "$tmp/as/verified" && mv "$tmp/as/v" "$tmp/as/verified"
}
flat
expect_pass "assemble: one target, unpacked flat" assemble TARGETS=$gnu
check "assemble: one target, unpacked flat, checksums" "$(cd "$tmp/as/dist" && sha256 -c checksums.txt | grep -c ': OK$')" 2
flat; rm "$tmp/as/build/b-v1.2.3-$gnu.tar.gz"
expect_fail "assemble: one target, unpacked flat, a missing archive" "rust-release-build-$gnu holds 'a-v1.2.3-$gnu.tar.gz'" assemble TARGETS=$gnu
flat; printf 'other bytes' >"$tmp/as/build/a-v1.2.3-$gnu.tar.gz"
expect_fail "assemble: one target, unpacked flat, changed bytes" "is not the one its verify job ran" assemble TARGETS=$gnu
flat; printf x >"$tmp/as/build/extra.tar.gz"
expect_fail "assemble: one target, unpacked flat, an extra file" "rust-release-build-$gnu holds" assemble TARGETS=$gnu
fresh; rm -r "$tmp/as/build/rust-release-build-$win"; mv "$tmp/as/build/rust-release-build-$gnu"/* "$tmp/as/build/"
rmdir "$tmp/as/build/rust-release-build-$gnu"
expect_fail "assemble: two targets planned, one artifact unpacked flat" "the build artifacts are" assemble

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
