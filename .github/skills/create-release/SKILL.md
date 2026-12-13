---
name: create-release
description: "Create and push a version-specific release branch from main. Accepts a full version or major, minor, or patch increment. Use when preparing a GitHub release branch."
argument-hint: "<version|major|minor|patch>"
user-invocable: true
---

## Inputs

* `Version`: bare `MAJOR.MINOR.PATCH`, `major`, `minor`, or `patch`.
* `RepoRoot`: optional checkout path.
* `Force`: confirm with the user before including all uncommitted changes.
* `ReuseMilestone`: confirm the matching milestone's name, state, and URL
  with the user before reuse, including when it is closed.

## Invocation

Run [New-Release.ps1](scripts/New-Release.ps1) from the repository root.
Preview first and show its output. If it reports a matching milestone, request
approval; if approved, add `$Arguments.ReuseMilestone = $true` and rerun the
preview.

```powershell
$Arguments = @{ Version = 'minor' }
$Preview = & ./.github/skills/create-release/scripts/New-Release.ps1 @Arguments -WhatIf
$Preview
```

An explicit release request authorizes the live run after preview:

```powershell
$Arguments.Version = $Preview.Version
$Result = & ./.github/skills/create-release/scripts/New-Release.ps1 @Arguments -Confirm:$false
```

## Outputs

Report the structured result. This does not publish a GitHub Release. On error,
report the message and partial state; do not automatically retry after mutations.
Use `Get-Help` on the script for implementation details.
