#!/usr/bin/env bash
#
# Run by the security-scan workflow when the published image has vulnerabilities, after the image
# was rebuilt and scanned again. Opens a patch release PR when the rebuild fixes them, an issue
# when it doesn't help yet.
#
# Environment: REBUILT_SCAN (success or failure), BRANCH, RUN_URL, GH_TOKEN.

set -Eeuo pipefail

cd "$(dirname "$0")/.."

readonly CHART=helm/Chart.yaml

if [[ -n "$(gh pr list --head "$BRANCH" --state open --json number --jq '.[].number')" ]]; then
  echo "a patch release PR from ${BRANCH} is open already"
  exit 0
fi

# shortcut: a scan that failed for another reason (registry down) also gets here, the PR links the run to check
if [[ "$REBUILT_SCAN" != success ]]; then
  title="Published image has vulnerabilities a rebuild doesn't fix yet"
  if [[ -z "$(gh issue list --state open --search "in:title \"${title}\"" --json number --jq '.[].number')" ]]; then
    gh issue create --title "$title" --body "Alpine hasn't shipped the fixes yet. The weekly scan retries; see ${RUN_URL}"
  fi
  exit 0
fi

# A version that has no tag yet is unreleased work on main: the entry joins it
version="$(sed -n 's/^version: *//p' "$CHART")"
keep=1
if ! git ls-remote --exit-code --tags origin "refs/tags/v${version}" >/dev/null; then
  next="$version"
elif [[ "$version" == *-* ]]; then
  next="${version%%-*}" # a released candidate: the final release gets the fixes
else
  IFS=. read -r major minor patch <<<"$version"
  next="${major}.${minor}.$((patch + 1))"
  keep=0
fi
scripts/release.sh "$next" >/dev/null

# The new entry goes first; the released version's entries are dropped
ENTRY=$'    - kind: security\n      description: Rebuilt with the latest Alpine package security fixes' KEEP="$keep" awk '
  /^  artifacthub\.io\/changes: \|/ { print; print ENVIRON["ENTRY"]; inside = 1; next }
  inside && /^    / { if (ENVIRON["KEEP"] == 1) print; next }
  { inside = 0; print }
' "$CHART" >"${CHART}.new"
mv "${CHART}.new" "$CHART"
scripts/check-version.sh

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git switch -c "$BRANCH"
git commit -am "Release ${next}: rebuilt image"
git push --force origin "$BRANCH"

gh pr create --base main --head "$BRANCH" --title "Release ${next}: rebuilt image" --body "$(
  cat <<EOF
Opened by the security-scan workflow: ${RUN_URL}

The published image has vulnerabilities (see the scan there), a rebuild from main has none.

CI doesn't run on PRs opened with the workflow token: close and reopen this PR to run it.
After merging, push the tag \`v${next}\` on the merge commit to publish.
EOF
)"
