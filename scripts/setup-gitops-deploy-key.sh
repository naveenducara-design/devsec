#!/usr/bin/env bash
# One-time: give the CI "gitops" job a repo-scoped write key, so it can push the digest
# commit past the protect-main ruleset ("Deploy keys" is the only bypass actor).
# The private key goes straight into a GitHub environment secret, then is shredded locally.
set -euo pipefail
REPO=${1:-naveenducara-design/devsec}
tmp=$(mktemp -d); trap 'shred -u "$tmp"/k* 2>/dev/null; rm -rf "$tmp"' EXIT
ssh-keygen -q -t ed25519 -N '' -C "gitops-bot@$REPO" -f "$tmp/key"

# 1. dedicated environment: only main may use it (no reviewers, because publish already gated)
echo '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
  | gh api -X PUT "repos/$REPO/environments/gitops" --input - >/dev/null
gh api -X POST "repos/$REPO/environments/gitops/deployment-branch-policies" -f name=main -f type=branch >/dev/null 2>&1 || true

# 2. private key -> environment secret (encrypted client-side by gh)
gh secret set GITOPS_DEPLOY_KEY --env gitops --repo "$REPO" < "$tmp/key"

# 3. public key -> deploy key with write access
gh api -X POST "repos/$REPO/keys" -f title="gitops-bot (CI digest promotion)" \
  -f key="$(cat "$tmp/key.pub")" -F read_only=false --jq '"deploy key id=\(.id) added (write)"'
echo "Done. Private key stored only in the 'gitops' environment secret."
