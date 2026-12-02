#!/bin/bash
# What upstream (tranvuongquocdat/SideScreen) has that the fork hasn't triaged yet.
#
# Reads the sync point and the PR table from UPSTREAM_SYNC.md, fetches
# upstream/main WITHOUT tags (upstream's numeric tags collide with the fork's
# versions, and release.yml fires on numeric tags), and lists:
#   - upstream commits after the sync point (NEW unless the ledger has a row);
#   - open upstream PRs: NEW (no row), CHANGED (head moved since triage), triaged.
#
# Exit codes: 0 nothing to triage, 3 something to triage, 2 setup or
# network error (no ledger, fetch or gh failed).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LEDGER="$ROOT_DIR/UPSTREAM_SYNC.md"
UPSTREAM_REPO="tranvuongquocdat/SideScreen"
cd "$ROOT_DIR"

[ -f "$LEDGER" ] || { echo "Missing $LEDGER" >&2; exit 2; }

if ! git remote get-url upstream >/dev/null 2>&1; then
    git remote add upstream "https://github.com/$UPSTREAM_REPO.git"
fi
git config remote.upstream.tagOpt --no-tags
git fetch --quiet --no-tags upstream main || { echo "git fetch upstream failed" >&2; exit 2; }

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
    pending=1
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
echo "== Backlog in the ledger (deferred / still to port; not counted as new)"
backlog="$(grep -E '^\| ' "$LEDGER" | grep -E '\| (deferred|partial) \|' | grep -iE '\| deferred \||still to port|deferred and needs' || true)"
if [ -z "$backlog" ]; then
    echo "   none"
else
    while IFS= read -r row; do
        id="$(printf '%s' "$row" | awk -F'|' '{ gsub(/ /, "", $2); print $2 }')"
        title="$(printf '%s' "$row" | awk -F'|' '{ sub(/^ +/, "", $5); sub(/ +$/, "", $5); print $5 }')"
        verdict="$(printf '%s' "$row" | awk -F'|' '{ gsub(/ /, "", $6); print $6 }')"
        # Commit rows have Date/Subject/Verdict in columns 3/4/5 instead.
        if [[ "$id" != \#* ]]; then
            title="$(printf '%s' "$row" | awk -F'|' '{ sub(/^ +/, "", $4); sub(/ +$/, "", $4); print $4 }')"
            verdict="$(printf '%s' "$row" | awk -F'|' '{ gsub(/ /, "", $5); print $5 }')"
        fi
        printf '   %-9s %-8s %s\n' "$verdict" "$id" "$title"
    done <<< "$backlog"
fi

echo
if [ "$pending" -eq 0 ]; then
    echo "Nothing new to triage (the backlog above still needs owner decisions or ports)."
    exit 0
fi
echo "Triage the NEW / CHANGED items and record them in UPSTREAM_SYNC.md (runbook at its end)."
exit 3
