---
title: GitHub Branch and Release Image Versioning Design
description: High-level design for branch-specific GHCR image tags, release branches, and release cleanup automation
post_title: GitHub Branch and Release Image Versioning Design
author1: David Lee
post_slug: github-branch-image-versioning-design
featured_image: https://github.githubassets.com/images/modules/logos_page/GitHub-Mark.png
categories:
  - engineering
tags:
  - github-actions
  - ghcr
  - branch-management
  - release-automation
ai_note: Created with AI assistance and requires maintainer review
summary: Defines simple mutable image tags for development branches and immutable version tags for releases.
post_date: 2026-09-13
author: Eklee KeyVault maintainers
ms.date: 2026-09-13
ms.topic: design
keywords:
  - branch image tags
  - GitHub Container Registry
  - release branches
  - semantic versioning
estimated_reading_time: 5
---

## Status

Proposed

## Relationship to release versioning

This proposal updates the initial tag-only release model described in the
[GitHub Release and Container Versioning Design](release-versioning-design.md).
If this proposal is approved, its release-branch lifecycle and image-tag rules
take precedence for future workflow implementation.

## Decision summary

GitHub Actions will publish a mutable GHCR image tag for each development branch.
The tag is derived from the branch name and is overwritten whenever that branch
changes.

Release branches will use the `release/<version>` naming convention. Their image
tag will be normalized to `release-<version>`, because container image tags cannot
contain `/`. This tag is also mutable while the release branch is being stabilized.

When a release branch is merged into `main`, release automation will publish the
final image with the bare semantic version, such as `1.2.3`. The final version tag
will not be silently overwritten by later workflow runs.

Merged development branches and merged release branches will be deleted by GitHub
Actions after their pull requests are merged.

## Goals

* Make development images easy to identify by branch.
* Allow a branch image tag to follow the latest commit on that branch.
* Provide a clear release-candidate tag while a release is being stabilized.
* Publish a simple semantic version tag for each completed release.
* Delete branches that have been merged and no longer require maintenance.
* Keep the workflow and naming rules small enough to understand at a glance.

## Non-goals

* Maintaining multiple release versions from the same branch.
* Treating mutable branch tags as deployment or audit identities.
* Automatically deleting protected branches such as `main`.
* Reusing a published semantic version for different source code.
* Adding a separate versioning scheme for Azure infrastructure.

## Naming model

Git branch names and container image tags use related but distinct formats.

| Source | Example branch or tag | GHCR image tag | Behavior |
| --- | --- | --- | --- |
| Development branch | `feat/24-self-discover-storage` | `branch-feat-24-self-discover-storage-2205fb2a74c5` | Mutable |
| Release branch | `release/1.2.3` | `release-1.2.3-88ded65193eb` | Mutable |
| Completed release | Git tag `1.2.3` | `1.2.3` | Immutable |

Branch names are normalized by converting them to lowercase, replacing `/` and
other unsupported characters with `-`, and limiting the result to a safe image-tag
length. A 12-character SHA-256 prefix of the original branch name is appended to
the normalized tag. The resulting tag is an alias for the branch's latest
successful build.

The commit SHA remains available as a separate image tag or digest for precise
identification. Consumers that need reproducibility should use the digest rather
than a branch tag.

## Release lifecycle

1. A development branch is pushed.
2. GitHub Actions builds the image and updates its branch-specific GHCR tag.
3. A `release/<version>` branch is created when release stabilization begins.
4. GitHub Actions builds the release candidate and updates `release-<version>`.
5. Fixes merged into the release branch rebuild and overwrite that candidate tag.
   The release branch head must pass push CI before promotion to `main`.
6. When a same-repository `release/MAJOR.MINOR.PATCH` pull request merges into
   `main`, CI passes the bare version and merge SHA to the Docker build. The UI
   and API use that build's release metadata.
7. CI deploys the pushed digest to the permanent main/dev app and runs hosted
   Playwright. Only after the tests pass does it upload the digest record for
   that run and attempt. The attempt's `run-<id>-<attempt>` tag keeps the manifest
   reachable; promotion does not resolve that tag, `latest`, or the candidate.
8. After successful CI, promotion reads that attempt's validated digest, creates
   the Git tag and GitHub Release, and publishes the original GHCR manifest bytes
   under the bare semantic tag. It does not rebuild the image. Cleanup then
   removes the release candidate only if its package version is safe to delete.

Full CI runs on every push to `main` or `release/*`, including documentation-only
pushes, so a release head or merge cannot miss validation. On work branches, CI
checks the changed files first and skips the build, deployment, and hosted tests
when no application build input changed. If the push comparison base is
unavailable, it runs full CI. An unrelated push to `main` does not publish a
semantic release.

### Required checks on `main`

In **Settings > Rules > Rulesets**, edit the active `main branch` ruleset.
Keep its default-branch target and pull request requirement. Enable
**Require status checks to pass** and add both checks from **GitHub Actions**:

| Required check | What it verifies |
| --- | --- |
| `release/promotion-policy` | The PR targets `main` from a same-repository `release/MAJOR.MINOR.PATCH` branch. Leading zeroes, `v` prefixes, and suffixes are rejected. |
| `release/head-ci` | Push CI on the current release head passed setup, .NET and npm checks, image build and push, deployment, and hosted Playwright. |

Add these requirements only for `main`, not for work-branch PRs into release
branches. The PR policy reads branch metadata without checking out PR code, so
the updated policy must be on `main` before enabling enforcement. GitHub may
require a recent successful run before a check appears in the picker. After
rollout, let a release branch containing the updated push workflow pass CI and
open a release PR to `main` before configuring the checks. Confirm both appear
as required in the PR and that their expected source is GitHub Actions. Keep
these check names unique across workflows.

The push workflow reports `release/head-ci` on the pushed SHA. Missing, queued,
failed, or canceled CI does not pass, and a result on an older SHA does not
carry forward. The PR updates when push CI completes; rerun failed CI on the
same head or push a new commit to retry without reopening the PR. Keep release
and `main` pushes exempt from the work-branch path filter. If the head commit
suppressed Actions with `[skip ci]`, push a new commit without the skip directive.

The live `main branch` ruleset had no required status checks when issue #77 was
implemented. A maintainer still needs to enable both checks and confirm on a
live release PR that merging is blocked while CI is pending and unblocked after
it succeeds. Post-merge publication still requires successful CI on `main`.

### Retrying promotion

Rerun the failed promotion job against the original successful CI attempt when
possible. The validated digest record is retained for 30 days. If the record is
unavailable, rerunning only failed CI jobs can leave the new attempt without a
record. Rerun **all** CI jobs for an unpublished release to repeat deployment and
validation and create a new record. Promotion never falls back to another
attempt or an image tag.

An existing Git tag or GitHub Release must identify the same merge SHA; an
existing semantic GHCR tag must also identify the exact validated digest. A retry
with matching identities completes missing steps. If a published GitHub Release
has lost its semantic GHCR tag, promotion stops rather than guessing its original
digest. A rebuild may produce a
different digest even for the same SHA. Do not republish a version to replace its
image; use a new version instead.

## Branch cleanup automation

One GitHub Actions workflow will handle merged-branch cleanup. It will run when a
pull request is closed and will continue only when all of these conditions hold:

* The pull request was merged.
* The source branch is in the same repository.
* The source branch is not protected.
* The target branch is an allowed release or development branch.

The workflow will delete:

* A normal source branch after it is merged into a release branch.
* A `release/<version>` branch after it is merged into `main`.

The [required checks on `main`](#required-checks-on-main) prevent direct
development-branch merges from bypassing the release and cleanup lifecycle.

For each accepted merge, the cleanup workflow also deletes the corresponding
temporary Azure Container App and matching mutable GHCR image version:

* `branch-<normalized-branch>-<12-char-ref-hash>` for a normal source branch.
* `release-<normalized-version>-<12-char-ref-hash>` for a release branch.

The workflow uses the GitHub package API with `packages: write` and matches the
exact image tag and the merged branch head SHA. Because deletion removes the
whole package version, cleanup skips versions with any other tag. This preserves
newer branch builds, semantic tags, and run-specific manifests. Promotion and
cleanup serialize their package operations. As before, candidate images are
temporary: an app still pinned to a retired candidate may need redeployment
before it can pull a replacement replica.

Restrict GHCR package write access to trusted maintainers and repository
automation. GHCR permits authorized writers to replace tags; workflow checks and
serialization govern this automation, not external package writers. Use the
validated digest when you need a pin that cannot change.

The cleanup action will use narrowly scoped repository write permission and will not
delete a branch when the pull request was closed without merging.

## Overwrite policy

Mutable aliases can be overwritten by design:

* Development branch tags follow the latest successful commit on the branch.
* `release-<version>` follows the latest successful commit on the release branch.

Semantic version tags are different. A workflow rerun is idempotent only for
the same source commit and image digest. A corrected release should use a new
patch version instead of silently changing an existing release.

This policy keeps branch testing convenient without weakening the meaning of a
published release.

## Workflow boundaries

The implementation should use separate workflow responsibilities:

* Build and publish branch images for non-release branches.
* Build and publish the release-candidate image for `release/<version>` branches.
* Create the semantic Git tag and publish the final image after the release branch
  is merged into `main`.
* Delete merged branches in a small, independently auditable cleanup workflow.

All released deployments should use a digest or an immutable semantic version tag.
Branch and release-candidate tags are intended for testing and validation only.

## Trade-offs

Branch-specific mutable tags are simple and make the current build easy to find,
but the tag can change after a deployment or test has started. Commit tags and
digests provide the precise fallback when that distinction matters.

Automatically deleting merged branches keeps the repository tidy and prevents
stale development branches from accumulating. It also removes a convenient place
to inspect old branch-only commits, so the pull request and its commits remain the
durable review record.

Using the same version in the release branch name, Git tag, and final image tag
reduces translation between GitHub and GHCR. The restriction against overwriting a
published version adds a small amount of release discipline and prevents an old
deployment reference from silently changing meaning.

## Follow-up implementation

The implementation should add the branch normalization, release-merge detection,
semantic tag creation, GHCR publication, and merged-branch deletion workflows. It
should also document the supported branch and image tag formats in the repository
deployment guidance.
