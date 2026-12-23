---
name: upstream-sync
description: Sync this fork with upstream tranvuongquocdat/SideScreen — find new upstream commits and open PRs, decide what applies to the fork, port it, have it reviewed, record it in UPSTREAM_SYNC.md and push. Use when asked to check upstream, pull upstream updates/fixes, look at upstream PRs, or run the periodic sync.
---

# Upstream sync

`UPSTREAM_SYNC.md` (repo root) is the source of truth: the ledger of every triaged upstream commit and PR, plus
the full runbook at its end. Read it first; this skill is the short version.

1. `scripts/upstream-check.sh` — fetches `upstream/main` without tags and prints NEW / CHANGED commits and open
   PRs (exit 3 = something to triage, 0 = nothing new), then the ledger's backlog (deferred items and fixes
   still to port). Exit 0: report "nothing new upstream" plus that backlog, and ask the owner whether to port
   any of it; don't silently stop.
2. For each NEW / CHANGED item: read the diff (`git show`, `gh pr diff N -R tranvuongquocdat/SideScreen`),
   check whether the fork already has it, and decide using the policy in the runbook (take fixes and diagnostics;
   skip Play Store / SideScreen Pro / website / release chores; defer redesigns, licensing and minSdk changes to the
   owner; reject wire-invariant breaks — see `CLAUDE.md`).
3. Branch `sync/upstream-<version>` off `main`. Cherry-pick with `-x` from
   `refs/remotes/upstream-pr/N` (`git fetch --no-tags upstream pull/N/head:refs/remotes/upstream-pr/N`); subject
   suffix `(upstream #N)`. Adapted ports: explain the differences in the commit body and credit the author with
   `Co-authored-by:`.
4. Verify locally (Mac: full Xcode for `swift build` / `swift test` / `swiftlint --strict`; Android: JDK 17 for
   `assembleDebug`, `:app:testDebugUnitTest`, ktlint). Say plainly what could not be run here.
5. Before pushing, get an independent review: T3 `delegate_task` with `target.providerInstanceId: codex`,
   `target.model: gpt-6.2-sol`, `target.options: {reasoningEffort: high}`, `role: review`, `mode: async`. The brief
   must stand alone: repo path, branch, `git diff main..HEAD`, the wire invariants from `CLAUDE.md`, the upstream
   PR numbers and what each port changed. Ask for defects, not agreement. Fix findings, then re-review if the fixes
   are substantial.
6. Record: rows + `sync-point` marker in `UPSTREAM_SYNC.md`, the sync line in `CLAUDE.md`, `[Unreleased]` in
   `CHANGELOG.md`.
7. Push the branch by name (never `--tags`). Don't open a PR on the fork (owner's rule): run both build workflows on
   the branch with `gh workflow run`, then merge into `main` with a merge commit once they are green. Do not bump `VERSION` or tag a release unless the owner asks.
8. Report to the owner: what was taken, adapted, skipped, deferred (with the decision they need to make), and
   what was not verified on a device.
