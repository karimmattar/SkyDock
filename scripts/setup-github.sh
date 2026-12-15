#!/bin/bash
# Applies SkyDock's repository protection on GitHub:
#
#   * Rulesets (.github/rulesets): main only changes through pull requests with passing CI,
#     with no force pushes or deletion; outside changes need a code owner's approval; v* tags
#     can only be created by admins and never moved or deleted.
#   * Merge settings: squash or rebase only (linear history), branches deleted after merging.
#   * The `release` environment: only v* tags can deploy to it, and you approve each release.
#   * Actions: read-only token by default; workflows can't approve pull requests.
#   * Security: Dependabot alerts and security updates, secret scanning with push protection,
#     private vulnerability reporting, immutable releases.
#
# Run it once after creating the repository on GitHub and pushing main, and again whenever
# .github/rulesets changes: rulesets are matched by name and updated in place.
#
# Usage: scripts/setup-github.sh [owner/repo]     (default: the slug in SkyDockInfo.swift)
# Needs: GitHub CLI logged in as a repository admin (brew install gh && gh auth login)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

REPO="${1:-$(sed -n 's/.*static let repositorySlug = "\(.*\)".*/\1/p' Sources/SkyDockKit/SkyDockInfo.swift | head -1)}"
if ! command -v gh >/dev/null 2>&1; then
    echo "error: needs the GitHub CLI: brew install gh && gh auth login" >&2
    exit 69
fi
gh auth status >/dev/null
gh api "repos/$REPO" --jq '.permissions.admin' | grep -qx true || {
    echo "error: you need admin access to $REPO" >&2
    exit 77
}

step() { printf '\n→ %s\n' "$1"; }

step "Merge settings for $REPO"
gh api -X PATCH "repos/$REPO" \
    -F allow_merge_commit=false -F allow_squash_merge=true -F allow_rebase_merge=true \
    -F delete_branch_on_merge=true -F allow_update_branch=true \
    -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY >/dev/null

step "Security features"
gh api -X PUT "repos/$REPO/vulnerability-alerts" >/dev/null
gh api -X PUT "repos/$REPO/automated-security-fixes" >/dev/null
gh api -X PUT "repos/$REPO/private-vulnerability-reporting" >/dev/null
gh api -X PUT "repos/$REPO/immutable-releases" >/dev/null
gh api -X PATCH "repos/$REPO" --input - >/dev/null <<'JSON'
{"security_and_analysis": {"secret_scanning": {"status": "enabled"},
                           "secret_scanning_push_protection": {"status": "enabled"}}}
JSON

step "Actions: read-only token, no approving pull requests"
gh api -X PUT "repos/$REPO/actions/permissions/workflow" \
    -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false >/dev/null

step "Environment 'release': v* tags only, approved by $(gh api user --jq .login)"
ME="$(gh api user --jq .id)"
gh api -X PUT "repos/$REPO/environments/release" --input - >/dev/null <<JSON
{"wait_timer": 0, "prevent_self_review": false,
 "reviewers": [{"type": "User", "id": $ME}],
 "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
POLICY="$(gh api "repos/$REPO/environments/release/deployment-branch-policies" \
    --jq '.branch_policies[] | select(.name == "v*" and .type == "tag") | .id')"
if [ -z "$POLICY" ]; then
    gh api -X POST "repos/$REPO/environments/release/deployment-branch-policies" \
        -f name='v*' -f type=tag >/dev/null
fi

step "Rulesets"
for FILE in .github/rulesets/*.json; do
    NAME="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["name"])' "$FILE")"
    [ -n "$NAME" ] || { echo "error: no name in $FILE" >&2; exit 65; }
    ID="$(gh api "repos/$REPO/rulesets" --paginate --jq ".[] | select(.name == \"$NAME\") | .id")"
    if [ -n "$ID" ]; then
        gh api -X PUT "repos/$REPO/rulesets/$ID" --input "$FILE" >/dev/null
        echo "  updated: $NAME"
    else
        gh api -X POST "repos/$REPO/rulesets" --input "$FILE" >/dev/null
        echo "  created: $NAME"
    fi
done

printf '\nDone. Review them at https://github.com/%s/settings/rules\n' "$REPO"
