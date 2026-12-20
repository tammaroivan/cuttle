#!/usr/bin/env bash
# Publishes a nightly of the current commit, which must be on main: tags it nightly-YYYYMMDD-HHMM (UTC)
# and pushes the tag, which starts .github/workflows/nightly.yml (tests, signed build, pre-release).
#
#   scripts/nightly.sh
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "Commit your changes first: a nightly builds what's pushed." >&2; exit 1; }
git fetch -q origin
sha=$(git rev-parse HEAD)
git merge-base --is-ancestor "$sha" origin/main || { echo "Nightlies are built from main: merge and push $sha first." >&2; exit 1; }

tag="nightly-$(date -u +%Y%m%d-%H%M)"
git tag "$tag" "$sha"
git push -q origin "$tag"
echo "Tagged $(git log -1 --format='%h %s' "$sha") as $tag"
echo "Build:   https://github.com/tammaroivan/cuttle/actions/workflows/nightly.yml"
echo "Release: https://github.com/tammaroivan/cuttle/releases/tag/$tag (in ~10 minutes)"
