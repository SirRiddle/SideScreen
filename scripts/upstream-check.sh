#!/bin/bash
# What upstream (tranvuongquocdat/SideScreen) has that the fork hasn't triaged yet.
#
# Reads the sync point and the PR table from UPSTREAM_SYNC.md, fetches
# upstream/main WITHOUT tags (upstream's numeric tags collide with the fork's
# versions, and release.yml fires on numeric tags), and lists:
#   - upstream commits after the sync point (NEW unless the ledger has a row);
#   - open upstream PRs: NEW (no row), CHANGED (head moved since triage), triaged;
#   - the ledger's Backlog rows still `open` (owner decisions, fixes to port).
#
# Exit codes: 0 nothing new to triage, 3 something new to triage, 2 setup or
# network error (no ledger, git/gh missing or failing).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LEDGER="$ROOT_DIR/UPSTREAM_SYNC.md"
UPSTREAM_REPO="tranvuongquocdat/SideScreen"
cd "$ROOT_DIR"

[ -f "$LEDGER" ] || { echo "Missing $LEDGER" >&2; exit 2; }

if ! git remote get-url upstream >/dev/null 2>&1; then
    git remote add upstream "https://github.com/$UPSTREAM_REPO.git" || { echo "git remote add failed" >&2; exit 2; }
fi
git config remote.upstream.tagOpt --no-tags || { echo "git config failed" >&2; exit 2; }
git fetch --quiet --no-tags upstream main || { echo "git fetch upstream failed" >&2; exit 2; }
git rev-parse --verify --quiet upstream/main >/dev/null || {
    echo "upstream/main missing after fetch (check remote.upstream.fetch)" >&2
    exit 2
}

SYNC_POINT="$(sed -n 's/^<!-- sync-point: \([0-9a-f]\{7,40\}\) -->$/\1/p' "$LEDGER" | head -1)"
[ -n "$SYNC_POINT" ] || { echo "No <!-- sync-point: <sha> --> marker in $LEDGER" >&2; exit 2; }
git cat-file -e "$SYNC_POINT^{commit}" 2>/dev/null || { echo "Sync point $SYNC_POINT not found after fetch" >&2; exit 2; }

# Ledger rows start with a 7–40 char SHA (commits) or "#N | <head sha>" (PRs).
# Compare by prefix: git may print longer abbreviations than the ledger stores.
ledger_shas="$(grep -oE '^\| [0-9a-f]{7,40} ' "$LEDGER" | tr -d '| ' || true)"
in_ledger() {
    local full="$1" short
    for short in $ledger_shas; do
        [[ "$full" == "$short"* ]] && return 0
    done
    return 1
}

pending=0
setup_error=0
echo "Sync point: $(git log -1 --format='%h %ad %s' --date=short "$SYNC_POINT")"
echo
echo "== Upstream commits after the sync point"
commits="$(git log --reverse --format='%H%x09%ad%x09%s' --date=short "$SYNC_POINT..upstream/main")"
if [ -z "$commits" ]; then
    echo "   none"
else
    while IFS=$'\t' read -r sha date subject; do
        if in_ledger "$sha"; then
            state="triaged"
        else
            state="NEW"
            pending=1
        fi
        printf '   %-8s %s %s  %s\n' "$state" "${sha:0:7}" "$date" "$subject"
    done <<< "$commits"
fi

echo
echo "== Open upstream PRs"
if ! command -v gh >/dev/null 2>&1; then
    echo "   gh (GitHub CLI) not installed: list them at https://github.com/$UPSTREAM_REPO/pulls"
    setup_error=1
else
    if ! prs="$(gh pr list -R "$UPSTREAM_REPO" --state open --limit 200 \
        --json number,headRefOid,updatedAt,title \
        --jq '.[] | [(.number|tostring), .headRefOid, .updatedAt[0:10], .title] | @tsv')"; then
        echo "gh pr list failed (not logged in? run: gh auth status)" >&2
        exit 2
    fi
    if [ -z "$prs" ]; then
        echo "   none"
    fi
    while IFS=$'\t' read -r num head updated title; do
        [ -n "$num" ] || continue
        row="$(grep -E "^\| #$num \|" "$LEDGER" | head -1 || true)"
        if [ -z "$row" ]; then
            state="NEW"
            pending=1
        else
            seen="$(printf '%s' "$row" | awk -F'|' '{ gsub(/[ `]/, "", $3); print $3 }')"
            if [ "${#seen}" -ge 7 ] && [[ "$head" == "$seen"* ]]; then
                state="triaged"
            else
                state="CHANGED(was $seen)"
                pending=1
            fi
        fi
        printf '   %-20s #%-4s %s %s  %s\n' "$state" "$num" "${head:0:7}" "$updated" "$title"
    done <<< "$prs"
fi

echo
echo "== Backlog (open rows of the ledger's Backlog table; not counted as new)"
backlog="$(grep -E '^\| B[0-9]+ \|' "$LEDGER" | grep -E '\| open \|$' || true)"
backlog_open=0
if [ -z "$backlog" ]; then
    echo "   none"
else
    backlog_open=1
    while IFS='|' read -r _ id ref kind what _; do
        id="${id// /}"
        ref="$(echo "$ref" | sed 's/^ *//; s/ *$//')"
        kind="$(echo "$kind" | sed 's/^ *//; s/ *$//')"
        what="$(echo "$what" | sed 's/^ *//; s/ *$//')"
        printf '   %-3s %-15s %-19s %s\n' "$id" "$ref" "$kind" "$what"
    done <<< "$backlog"
fi

echo
if [ "$setup_error" -ne 0 ]; then
    echo "Could not check everything (see above)." >&2
    exit 2
fi
if [ "$pending" -eq 0 ]; then
    if [ "$backlog_open" -eq 1 ]; then
        echo "Nothing new to triage (the backlog above still needs owner decisions or ports)."
    else
        echo "Nothing new to triage."
    fi
    exit 0
fi
echo "Triage the NEW / CHANGED items and record them in UPSTREAM_SYNC.md (runbook at its end)."
exit 3
