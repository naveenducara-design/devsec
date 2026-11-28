#!/usr/bin/env bash
# One-time: replace placeholders with your real GitHub owner/repo.
#   ./scripts/configure.sh <github-owner> <github-repo>
set -euo pipefail
cd "$(dirname "$0")/.."
owner=${1:?github owner}; repo=${2:?github repo}
ghcr_owner=${owner,,}   # GHCR image paths must be lowercase
files=$(grep -rlE 'GITHUB_OWNER|GITHUB_REPO|GHCR_OWNER' \
        argocd policies k8s README.md 2>/dev/null || true)
for f in $files; do
  sed -i "s/GHCR_OWNER/$ghcr_owner/g; s/GITHUB_OWNER/$owner/g; s/GITHUB_REPO/$repo/g" "$f"
  echo "configured $f"
done
echo "Done. repo=$owner/$repo image=ghcr.io/$ghcr_owner/secure-payments-api"
