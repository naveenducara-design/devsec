#!/usr/bin/env bash
# Pin every `uses: owner/repo[/path]@<tag>` in workflows to the full commit SHA of the
# newest release within that major version, keeping the tag as a comment.
# Mutable tags can be force-pushed by an attacker (real-world supply-chain attacks did
# exactly this); a 40-char SHA cannot. Dependabot keeps the pins fresh afterwards.
set -euo pipefail
shopt -s nullglob
for wf in .github/workflows/*.yml; do
  grep -oE 'uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@v[0-9][^ #]*' "$wf" | sort -u | while read -r _ ref; do
    action=${ref%@*}; want=${ref#*@}; repo=$(cut -d/ -f1-2 <<<"$action"); major=${want%%.*}
    tag=$(git ls-remote --tags --refs "https://github.com/$repo" \
          | awk -F/ '{print $3}' | grep -E "^${major}(\.[0-9]+){0,2}$" | sort -V | tail -1)
    [[ -z $tag ]] && { echo "!! no tag for $repo $major" >&2; continue; }
    # prefer the peeled commit of annotated tags
    sha=$(git ls-remote --tags "https://github.com/$repo" "refs/tags/$tag^{}" | cut -f1)
    [[ -z $sha ]] && sha=$(git ls-remote --tags "https://github.com/$repo" "refs/tags/$tag" | cut -f1)
    sed -i -E "s#uses: ${action}@${want}( \#.*)?\$#uses: ${action}@${sha} \# ${tag}#" "$wf"
    printf '%-45s %-8s -> %s (%s)\n' "$action" "$want" "$sha" "$tag"
  done
done
