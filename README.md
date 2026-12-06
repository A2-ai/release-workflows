# release-workflows

Reusable GitHub Actions workflows for releasing A2-ai's software. Each pattern is one reusable workflow that a
repository calls from its own release workflow, with the checks that make a release trustworthy kept in one place
instead of copied into every repository.

## Patterns

| Pattern | Workflow | For | Documentation | Proven by |
| --- | --- | --- | --- | --- |
| Rust command-line tools | [`rust-release.yml`](.github/workflows/rust-release.yml) | pharos, rv, dvs2 and other Rust CLIs | [`rust/README.md`](rust/README.md) | [rust-build-ci-example](https://github.com/A2-ai/rust-build-ci-example) |

## Layout

```
.github/workflows/<pattern>-release.yml   the reusable workflow (GitHub requires them to live here)
.github/workflows/ci.yml                  lint and tests for this repository
<pattern>/README.md                       the pattern's documentation: inputs, outputs, contracts, limits
<pattern>/scripts/                        the workflow's helper scripts
<pattern>/tests/                          tests for those scripts that need no real build
```

A new pattern (another language, R packages, ...) adds its own workflow file and its own directory. Patterns share
nothing but this repository's version, so changing one cannot break another.

## Calling a pattern

Call the workflow as a job, pinned to a **full commit SHA**, with the version as a comment, and grant the job the
permissions the pattern's documentation asks for:

```yaml
jobs:
  release:
    permissions:
      contents: write
      id-token: write
      attestations: write
    uses: A2-ai/release-workflows/.github/workflows/rust-release.yml@<full commit sha> # v0.1.1
    with:
      bins: mytool
      version-package: mytool
```

A reusable workflow runs in the caller's context: `github.*`, the token and the checkout are the caller's. A
workflow's helper scripts are not in the caller's checkout, so each job fetches them from this repository **at the
same commit the caller pinned** (the `job.workflow_sha` context) and fails if it got anything else. Pinning the
workflow pins its scripts too. Nothing is ever fetched from a branch.

This repository is public, so any repository can call it, public or private. If it ever becomes private or
internal, callers need access granted under Settings, Actions, Access.

## Versions and upgrades

- **Releases are tags `vX.Y.Z` on this repository**, one version for the whole repository. While the version is
  0.x, a minor bump may change inputs, outputs or asset names; after 1.0, only a major bump may. Each tag's GitHub
  release says what changed and what a caller must do.
- **Callers pin the full commit SHA of a tag**, never a branch or a tag name: a tag can be moved, a commit cannot.
  The version comment after the SHA (`# v0.1.1`) is what Dependabot reads.
- **Dependabot moves the pin.** A caller's `.github/dependabot.yml` with the `github-actions` ecosystem on `/`
  covers reusable workflows as well as actions; it opens a pull request when this repository tags a new version.
  Read the release notes, and merge when the caller's own dry run (a manual run of its release workflow) is green.
- **This repository's own actions** are pinned to commit SHAs the same way, and its Dependabot moves them.

## How a pattern is proven

Every pattern has an example repository that calls it exactly as a real caller would. Before a version is tagged:

1. This repository's CI is green: shellcheck on every script, actionlint on every workflow (with shellcheck on
   every `run:` block), and the script tests under dash, bash and busybox `sh`.
2. The example's release workflow, pinned to the candidate commit, passes a manual dry run on every target.
3. Negative runs show the checks fail when they should (a failing smoke script, a missing archive).
4. For a change that touches publishing or attestation, the example tags a release, and its archives are downloaded,
   checked against `checksums.txt`, and their attestations verified.

## Recommended repository settings for callers

- **Protect release tags** with a tag ruleset on `v*` that restricts creation, update and deletion to maintainers.
  The Rust workflow checks before publishing that the tag still names the commit it built, but only a ruleset stops
  someone moving a tag between releases.
- Keep `main` protected, so the commit being tagged went through review and CI.
