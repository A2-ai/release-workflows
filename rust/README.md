# Rust command-line tools

[`rust-release.yml`](../.github/workflows/rust-release.yml) builds a Rust repository's binaries for Linux, macOS and
Windows, checks each one on the machine it was built for (and the Linux ones again in a clean image), and publishes
them as a GitHub release with `checksums.txt` and build-provenance attestations. It is meant for pharos, rv, dvs2 and the org's other
Rust command-line tools. [rust-build-ci-example](https://github.com/A2-ai/rust-build-ci-example) calls it and is its
integration test.

## A caller to copy

`.github/workflows/release.yml` in the tool's repository:

```yaml
name: Release

on:
  push:
    tags: ["v*.*.*"]
  workflow_dispatch:

permissions:
  contents: read

jobs:
  release:
    permissions:
      contents: write      # create the release
      id-token: write      # sign the attestations
      attestations: write  # store the attestations
    uses: A2-ai/release-workflows/.github/workflows/rust-release.yml@<full commit sha> # v0.2.1
    with:
      bins: mytool
      version-package: mytool
      cargo-args: --features cli
```

plus a smoke script per binary, `.github/release/smoke/mytool.sh` (see [Smoke scripts](#smoke-scripts)), and the
`github-actions` ecosystem in `.github/dependabot.yml` so the pin moves.

- **A pushed tag `vX.Y.Z`** builds, checks, attests and publishes. The tag must be `v` (or `tag-prefix`) + the
  version of `version-package`.
- **A manual run** (Actions, Release, Run workflow) does everything except attesting and publishing, from any branch
  or tag, and keeps the archives as the run's `rust-release-dist` artifact for 7 days. Use it to try a change.

The workflow's own artifacts are all named `rust-release-*`; don't give the caller's own artifacts names starting
with that. Call the workflow once per run: a second call in the same run would make artifacts with the same names.

### Doing something after the release

The workflow's outputs let a caller chain jobs on it. For example, a Homebrew update that skips pre-releases:

```yaml
  homebrew:
    needs: release
    if: >-
      needs.release.result == 'success'
      && needs.release.outputs.published == 'true' && needs.release.outputs.prerelease == 'false'
    runs-on: macos-latest
    steps:
      - run: echo "bump the formula to ${{ needs.release.outputs.version }} (${{ needs.release.outputs.tag }})"
```

Gate on `needs.release.result == 'success'` as well as on the outputs: if the release workflow fails or is
cancelled, its outputs may be empty or partial. A job with `needs:` runs reliably. A separate workflow listening for
`release: created` does not run when the release is created with the workflow's own token, which is what this
workflow uses.

### Several tools in one repository

When a repository ships two tools that are versioned on their own, such as a command-line tool and a language server
in the same Cargo workspace, give each its own caller workflow, its own tag prefix and its own release:

```yaml
# .github/workflows/release.yml: mytool, on tags v1.2.0
on:
  push:
    tags: ["v*.*.*"]
  workflow_dispatch:
jobs:
  release:
    uses: A2-ai/release-workflows/.github/workflows/rust-release.yml@<full commit sha> # v0.2.1
    with:
      bins: mytool
      version-package: mytool
```

```yaml
# .github/workflows/release-mytool-server.yml: mytool-server, on tags mytool-server-v0.3.0
on:
  push:
    tags: ["mytool-server-v*.*.*"]
  workflow_dispatch:
jobs:
  release:
    uses: A2-ai/release-workflows/.github/workflows/rust-release.yml@<full commit sha> # v0.2.1
    with:
      bins: mytool-server
      version-package: mytool-server
      cargo-args: -p mytool-server
      tag-prefix: mytool-server-v
      make-latest: false
```

(each with the `permissions` block shown above). Then:

- **a tag releases one tool.** `v1.3.0` builds and publishes `mytool` only, and `mytool-server-v0.4.0` the server only.
  `v*.*.*` does not match `mytool-server-v0.4.0`, because a tag pattern matches from the start.
- **each tag must match its own package's version**, so a forgotten version bump stops the release before anything
  is built.
- **the archives carry each tool's own version**: `mytool-v1.3.0-TARGET.tar.gz` in release `v1.3.0`,
  `mytool-server-v0.4.0-TARGET.tar.gz` in release `mytool-server-v0.4.0`.
- **the repository's latest release stays the main tool's**, because the server's releases are created with
  `make-latest: false`. Installers that read `releases/latest` keep finding the main tool. A release published by hand
  from a draft can still be marked latest in GitHub's page, so an installer is safer if it looks for the newest
  release whose tag has its prefix.
- **release notes start at the tool's own previous release**: the newest published release whose tag is the same
  prefix + a version. The notes list every pull request merged in between, including ones that only touched the
  other tool.

Each tool's version lives in its own `Cargo.toml` (`version = ...`, not `version.workspace = true`), and is bumped when
that tool changes, including when a library it depends on in the workspace changes.

## Inputs

| Input | Default | Meaning |
| --- | --- | --- |
| `bins` | (required) | Binary names, separated by spaces. Each is built with `--bin NAME`, checked, smoke-tested and shipped. Letters, digits, `.`, `_`, `-`; no duplicates. |
| `version-package` | (required) | The Cargo package whose version (from `cargo metadata --locked`) names the release. A tag must be `v` + that version, and the version must be SemVer. |
| `cargo-args` | `""` | Added to `cargo build` and `cargo test`: `--features cli`, `-p dvs-cli`, `--features cli,extra`. Words separated by spaces; letters, digits and `. _ , = : / + @ -` only, so no quoting (write feature lists with commas). These are trusted Cargo options: the character rule keeps them from being read as shell, it does not limit what Cargo is asked to do. |
| `targets` | the six below, without `x86_64-apple-darwin` | Target triples to build, separated by spaces, from the [table](#targets). |
| `layout` | `per-binary` | `per-binary`: one archive per binary per target, `NAME-vVERSION-TARGET.tar.gz` holding just that binary. `per-target`: one archive per target, `ARCHIVE-vVERSION-TARGET.tar.gz` holding every binary. `.zip` on Windows. Binaries sit at the top of the archive. |
| `archive-name` | first of `bins` | `ARCHIVE` in `per-target` names. An error with `per-binary`. |
| `version-check` | `name-version` | What `--version` must print; see [below](#the---version-check). |
| `smoke-dir` | `.github/release/smoke` | Where the smoke scripts are, relative to the repository root. It must resolve, through any symbolic links, inside the repository. |
| `require-smoke` | `true` | Fail if a binary has no smoke script. |
| `draft` | `false` | Create the release as a draft. |
| `tag-prefix` | `v` | What comes before the version in the tag. A tag must be `tag-prefix` + the version of `version-package`: `v1.2.0`, or `server-v0.3.0` with `server-v`. Starts with a letter; letters, digits, `.`, `_`, `-`. See [Several tools in one repository](#several-tools-in-one-repository). |
| `make-latest` | `true` | Mark the release as the repository's latest. `false` for a second tool's releases. |
| `rust-toolchain` | `1.99.1` | The toolchain for every build and the tests. Set through `RUSTUP_TOOLCHAIN`, so it wins over a `rust-toolchain.toml`. Move it on purpose. |
| `macos-min` | `11.0` | `MACOSX_DEPLOYMENT_TARGET` for the macOS builds; the binary must declare exactly this minimum. |
| `extra-system-dlls` | `""` | Windows DLLs to allow on top of the built-in system list. The workflow takes the caller's word that these are present on every supported Windows; nothing stops this list naming a C runtime or third-party DLL. |
| `dnf-packages` | `""` | Extra packages for the AlmaLinux (gnu) builds, such as `perl cmake`. Package names only: a word starting with `-` is refused. |
| `apk-packages` | `""` | Extra packages for the Alpine (musl) builds. Package names only. |
| `brew-packages` | `""` | Extra Homebrew packages for the macOS builds. Package names only. |

The plan job checks every input before anything is built, reports every problem it finds with a clear message, and
stops: blank or duplicate `bins`, an unknown or repeated target, an unknown layout, an invalid version, a tag that
does not match, characters that could be read as shell syntax in the package lists or `cargo-args`, an option where a
package name belongs, a `smoke-dir` or smoke script that resolves outside the repository, and (with `require-smoke`)
a binary with no smoke script. It writes every list back out normalized (one space between words; CR, LF and tab
removed), and every later job uses those values, never the raw inputs.

## Outputs

| Output | Value |
| --- | --- |
| `version` | The release version, without the `v`. |
| `tag` | The tag that was published; empty if nothing was published. |
| `published` | `true` if a release (or draft) was created, `false` otherwise. |
| `prerelease` | `true` if the version has a `-` before any `+` (`1.2.0-rc.1`), `false` otherwise. |

Check `needs.<job>.result` before trusting them; see [above](#doing-something-after-the-release).

## Targets

| Target | Runner | Built in | Verified in | Needs |
| --- | --- | --- | --- | --- |
| `x86_64-unknown-linux-gnu` | `ubuntu-latest` | `almalinux:8` | `almalinux:8` | glibc 2.28 (RHEL 8 and later) |
| `aarch64-unknown-linux-gnu` | `ubuntu-24.04-arm` | `almalinux:9` | `almalinux:9` | glibc 2.34 (RHEL 9 and later) |
| `x86_64-unknown-linux-musl` | `ubuntu-latest` | `alpine:3`, by `docker run` | `busybox:latest` | no shared libraries (static) |
| `aarch64-unknown-linux-musl` | `ubuntu-24.04-arm` | `alpine:3`, by `docker run` | `busybox:latest` | no shared libraries (static) |
| `aarch64-apple-darwin` | `macos-latest` | the runner | – | macOS 11 (`macos-min`) |
| `x86_64-apple-darwin` (opt in) | `macos-15-intel` | the runner | – | macOS 11 (`macos-min`) |
| `x86_64-pc-windows-msvc` | `windows-latest` | the runner | – | Windows; no Visual C++ runtime |

Why:

- **A glibc build runs in the oldest OS it supports.** A binary needs the newest glibc symbol versions it was linked
  against, so building on an old system sets the floor. x86_64 goes back to RHEL 8; arm64 servers are newer, so RHEL
  9 is the floor there.
- **Everything is built natively, never cross-compiled.** The arm64 Linux targets build on GitHub's arm64 runners and
  Intel macOS on GitHub's Intel macOS runner, so no cross linker or cross C compiler is involved, and each binary is
  run where it was built. `macos-15-intel` is GitHub's last Intel image; when it is retired, `x86_64-apple-darwin`
  has to be cross-built on arm64 or dropped. It is opt-in because only rv ships it today.
- **musl builds use Alpine**, where musl is the system C library, so C code in dependencies (ring, blake3, SQLite,
  zstd) is compiled by musl's own compiler and the binary is static. Static means no shared libraries; the binary
  can still need files at run time, such as a certificate store, `/etc/resolv.conf` or its own resources. The job runs on the runner and only the build
  runs in Alpine through `docker run`: with an Alpine container job on the arm64 runner, `actions/checkout` failed to
  start.
- **Windows links the C runtime in** (`-C target-feature=+crt-static`), so a binary runs without the Visual C++
  redistributable.
- **One pinned toolchain** for every target and for the tests.

## What runs

1. **plan** checks the inputs, reads the version, on a tag checks the tag is `tag-prefix` + the version and finds the previous release with that prefix, and turns `targets`
   into one build matrix per family (gnu, musl, macOS, Windows) and the exact list of archives the release must
   hold. A family with no targets is skipped.
2. **test**: `cargo test --locked` with `cargo-args`, the pinned toolchain, on the commit being released.
3. **build**, per target: `cargo build --release --locked --target TARGET CARGO_ARGS --bin NAME...`, into `./target`
   whatever the repository's Cargo configuration says. The build sees a real git clone, and `GITHUB_SHA`, for a
   `build.rs` that embeds the commit.
4. **check**, per target, on the build machine, for each binary:
   - `--version` (see below);
   - architecture, and linkage: a gnu binary needs no glibc symbol newer than its floor and no shared library outside
     glibc and the GCC runtime (`libc`, `libm`, `libpthread`, `libdl`, `librt`, the dynamic loader, and
     `libgcc_s.so.1`, which every glibc system has); a musl binary has no interpreter and no shared libraries; a macOS
     binary links only `/usr/lib` and `/System/Library` and declares exactly `macos-min`; a Windows binary imports only
     DLLs on the built-in system list, `api-ms-win-core-*`, or `extra-system-dlls` (so, unless that input says
     otherwise, no C runtime DLL);
   - its smoke script, if it has one.

   Every inspection fails closed: if `readelf`, `objdump`, `otool`, `lipo` or `dumpbin` fails or prints nothing
   usable, the check fails rather than passing on an empty answer.
5. **package**: packs the archives, then lists each one, unpacks it into an empty directory, and requires exactly its
   binaries, byte for byte the ones that were checked. Each target's archives are uploaded as the artifact
   `rust-release-build-TARGET`.
6. **verify**, per Linux target: each archive, as uploaded, is unpacked on its own and its binaries run in a clean
   image with no build tools (the gnu ones in the OS of their floor, the musl ones in `busybox`): `--version` again,
   and the smoke script again, with the binary and the smoke directory mounted read-only. It then records the SHA-256
   of every archive it ran, as the artifact `rust-release-verified-TARGET`.
7. **assemble**, with read-only permissions: downloads exactly the planned `rust-release-build-*` artifacts, each into
   a directory of its own (never merged), and stops unless there is one per planned target and nothing else, each
   holds exactly its planned archives as plain files, no archive name appears twice, and every Linux archive has the
   digest its verify job recorded, so what is published is what was run. It then writes `checksums.txt` and uploads
   the archives and checksums as `rust-release-dist`. A manual run ends here.
8. **publish**, only for a pushed tag, and the only job with write permissions (`contents`, `id-token`,
   `attestations`). It runs no caller code: it downloads `rust-release-dist` by its artifact ID (download-artifact
   checks the artifact's digest), checks the file list and `checksums.txt` once more, attests provenance for every
   archive, checks the tag still names the commit that was built, and runs `gh release create --verify-tag` (so it
   never creates a tag), as a pre-release if the version has a `-` before any `+`, as a draft if `draft` is set,
   not marked latest if `make-latest` is false, with notes starting at the previous release with the same tag prefix
   (found by the plan job).

Logs record the versions that matter: the runner image, the OS release, `gcc` and the glibc package in the gnu build
containers, the Alpine release and `gcc`, `sw_vers`, the macOS SDK and `clang`, the Visual Studio version, `rustc -vV`
and `cargo -V`. Image digests: the scripts log the digest of every image they pull with `docker` (`alpine:3` for the
musl builds, and each verify image); the gnu build container (`almalinux:8`/`9`) is pulled by the runner, whose
"Initialize containers" step logs its digest.

## The `--version` check

The output must be exactly one line, with or without a final newline, after CR characters are removed (Windows
consoles end lines with CRLF); a blank line before or after it fails.
`version-check` says what the line must be; every comparison is exact, never a pattern:

| `version-check` | The line must be | For |
| --- | --- | --- |
| `name-version` | `NAME VERSION` | clap's default with the binary's own name |
| `name-version-commit` | `NAME VERSION (COMMIT)`, COMMIT being 7 to 40 lowercase hex digits that begin the commit being built | tools that embed the commit, such as the example |
| `version` | `WORD VERSION`, any one word | tools that print another name, such as clap's default, which prints the package name (`dvs-cli 0.5.1` for `dvs`) |
| `none` | not checked; `--version` is not run | tools whose `--version` is something else; check it in the smoke script |

VERSION is the version the plan job read, which on a tag is the tag without the `v`.

## Smoke scripts

The per-tool hook. For each binary NAME, if `<smoke-dir>/NAME.sh` exists in the calling repository, it runs. The
directory must resolve inside the repository, and each script inside the directory, through any symbolic links;
otherwise the plan job stops. (Symbolic links inside `fixtures/` are not checked, and ones that point outside the
smoke directory do not work in the verify image, where only the smoke directory is mounted.)

- **as** `sh <smoke-dir>/NAME.sh PATH_TO_BINARY`, with the binary's absolute path as the only argument;
- **with** `NAME` (the binary name), `VERSION` (the release version), `TARGET` (the target triple) and `FIXTURES`
  (`<smoke-dir>/fixtures`, which may not exist) in its environment;
- **in** a new, empty working directory it may write to;
- **where**: on the build machine after the checks above, for every target (Git Bash's `sh` on Windows, the system
  `sh` on macOS, busybox `sh` in Alpine), and again in the clean verify image for each Linux target (`sh` of
  AlmaLinux, or busybox). In the verify image the binary is at `/w/NAME`, the smoke directory is mounted read-only at
  `/smoke`, so `FIXTURES` is `/smoke/fixtures`, and there are no build tools. The containers happen to have the
  runner's network, but a smoke script should not need it.

It passes by exiting 0. Anything else fails the build (or the verify job), and with it the release. With
`require-smoke: true` (the default), a binary with no script fails too. The script is the caller's own check: the
workflow trusts what it decides, and runs it with the same permissions as the build (read-only), never in the job
that publishes.

Write it in **POSIX sh**: no arrays, no `[[ ]]`, no `pipefail`, nothing dash or busybox `sh` lacks. Exercise what can
break in a release build and not in `cargo test`: the native libraries the binary links (TLS, compression, hashing,
SQLite), file formats, a real command on a fixture. Do not rely on the network, on R, or on anything the clean
images do not have. For example:

```sh
#!/bin/sh
set -eu
bin=$1
"$bin" --help >/dev/null
"$bin" init
"$bin" add "$FIXTURES/data.csv"
"$bin" status | grep -q data.csv
```

## Where the scripts come from

A reusable workflow runs in the caller's checkout, so its helper scripts ([`scripts/`](scripts)) are not there. Each
job checks them out from this repository at `job.workflow_sha`, the commit of the workflow file that defines the
running job, which is the commit the caller pinned. The next step compares `git rev-parse HEAD` of that checkout
with `job.workflow_sha`, fails on any difference or an empty value, and logs both, for example:

```
workflow: A2-ai/release-workflows/.github/workflows/rust-release.yml@385d7d46adf53e67ce742d11296c28eebef2aa29
scripts:  385d7d46adf53e67ce742d11296c28eebef2aa29
```

The scripts are then moved out of the caller's working tree, to `$RUNNER_TEMP/release-scripts`, so the build sees
an unmodified checkout. `job.workflow_sha` is documented by GitHub but not available on GitHub Enterprise Server,
and actionlint 1.7.12 does not know it yet ([`.github/actionlint.yaml`](../.github/actionlint.yaml) ignores just
that message).

## Verifying a release

Each archive has an attestation signed by this workflow, for the calling repository. To check an archive came from
`A2-ai/mytool`'s release, built by this workflow:

```sh
shasum -a 256 -c checksums.txt --ignore-missing
gh attestation verify mytool-v1.2.0-x86_64-unknown-linux-gnu.tar.gz \
  --repo A2-ai/mytool \
  --signer-workflow A2-ai/release-workflows/.github/workflows/rust-release.yml
```

`--repo` is the tool's repository: the source the archive was built from. `--signer-workflow` is this workflow,
because the signing happens in it, not in the caller's `release.yml`; naming the caller's `release.yml` there fails.
Add `--source-ref refs/tags/v1.2.0` to also require the tag, or `--signer-digest <sha>` to require the commit of this
workflow the caller pinned.

For rust-build-ci-example's `ci-example-server-v0.5.0`, released on its own tag prefix, the certificate reads
(`gh attestation verify ... --format json`):

```
buildSignerURI:         https://github.com/A2-ai/release-workflows/.github/workflows/rust-release.yml@385d7d46adf53e67ce742d11296c28eebef2aa29
buildSignerDigest:      385d7d46adf53e67ce742d11296c28eebef2aa29
sourceRepositoryURI:    https://github.com/A2-ai/rust-build-ci-example
sourceRepositoryRef:    refs/tags/ci-example-server-v0.5.0
sourceRepositoryDigest: c0940904b02e41df4f3439269ea0bf541f991e3f
buildConfigURI:         https://github.com/A2-ai/rust-build-ci-example/.github/workflows/release-ci-example-server.yml@refs/tags/ci-example-server-v0.5.0
```

`gh attestation verify` prints nothing when its output is not a terminal; check its exit status, or use
`--format json`.

## What the checks establish, and what they do not

They establish, for every archive that is published:

- it was built from the tagged commit, with the pinned toolchain and `--locked` dependencies, by this workflow at the
  commit the caller pinned (the attestation records both);
- its binaries are for the right architecture and declare the right linkage: the glibc floor, and only glibc and the
  GCC runtime, for gnu; no shared libraries for musl; only system libraries on macOS; on Windows only DLLs on the
  built-in list or in `extra-system-dlls`, which the caller vouches for; the macOS minimum;
- with the default `version-check` and `require-smoke: true`, they start, print the right version, and pass the tool's
  smoke script, on the build machine and, for Linux, in the oldest userspace they claim. With `version-check: none`
  and `require-smoke: false`, a binary need never have run at all; each setting removes its part of this guarantee;
- the release holds exactly the planned archives, each holding exactly its binaries; the Linux ones are byte for byte
  the ones the verify jobs ran; and `checksums.txt` matches them.

They do not establish:

- **that a binary runs on the oldest system it declares.** The verify images are that OS's userspace on the runner's
  kernel and CPU, not a real RHEL 8 machine. macOS and Windows binaries are only run on the build runner (macOS 15 or
  later, Windows Server 2025), not on macOS 11 or a clean Windows install. A binary can still call a symbol a system
  lacks on a path the smoke script does not reach.
- **more than the smoke script covers.** The checks run the tool on one CPU; runtime-selected assembly paths for other
  CPUs are not reached.
- **that a static musl binary needs nothing at run time.** It needs no shared libraries; certificate stores, DNS
  configuration and the tool's own resources are another matter, covered only as far as the smoke script goes.
- **that the caller's code is benign.** Build scripts and smoke scripts run as the same user as the helper scripts
  and could change them; fetching the scripts at the pinned commit prevents accidents, not a hostile caller. The
  attestation says which workflow built an archive from which source, not that the source is trustworthy.
- **reproducibility.** The builds are locked but not byte-for-byte reproducible: container images (`almalinux:8`,
  `alpine:3`, `busybox:latest`) and OS packages are not pinned, so they get security fixes (the digests are logged, as
  above);
  the rustup installer is fetched from `sh.rustup.rs` without a pinned digest; runner images and SDKs move; and
  archive metadata (timestamps, owners, permissions) is not normalized.
- **dynamic loading.** The linkage checks read what a binary imports; a library loaded at run time on an untested
  path is not seen.

## Notes and limits

- **No caching.** Every build starts cold. That keeps release builds independent of cache contents; add a dependency
  cache only with keys covering target, libc, toolchain, features and flags.
- **The test job runs on Linux x86_64 only**, with `cargo-args`. Platform-specific tests belong in the caller's CI.
- **Archives are not normalized**, as above. Their checksums are what consumers pin.
- **Tag protection** is the caller's job: see the repository [README](../README.md#recommended-repository-settings-for-callers).
  The check that the tag still names the built commit and the `gh release create` that follows are two API calls;
  only a tag ruleset closes the gap between them.
- **macOS and Windows archives** are unpacked and compared byte for byte with the checked binaries after packing,
  but the unpacked copies are not run again; their digests are bound by the artifact itself, not by a verify job.
- **The script tests** ([`tests/run.sh`](tests/run.sh), run by CI under dash, bash and busybox `sh`, with every
  helper run under that shell) cover input checking, the `--version` check, the smoke hook, packaging and assembly.
  `build.sh`, `build-in-alpine.sh`, `check-binaries.sh` and `verify-archives.sh` need a toolchain, real binaries or
  docker, and are covered by rust-build-ci-example's release runs instead.
- **Windows on arm64** is not a supported target yet; GitHub has `windows-11-arm` runners if it is needed.
