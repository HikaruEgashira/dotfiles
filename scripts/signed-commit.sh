#!/usr/bin/env bash
# 作業ツリーの file を、GitHub が署名する commit 1 つにして branch の先頭へ置く。親は現在の HEAD。commit の SHA を出力する。
# Usage: signed-commit.sh <branch> <headline> <file>...
set -euo pipefail

[ "$#" -ge 3 ] || {
  echo "usage: $0 <branch> <headline> <file>..." >&2
  exit 2
}
branch=$1 headline=$2
shift 2
repo=${GITHUB_REPOSITORY:?}
base=$(git rev-parse HEAD)
# branch を base に戻すと open な PR が閉じるので、別名の branch で commit を作ってから付け替える
staging=$branch-staging-${GITHUB_RUN_ID:-local}
work=$(mktemp -d)
cleanup() {
  gh api -X DELETE "repos/$repo/git/refs/heads/$staging" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

gh api "repos/$repo/git/refs" -f ref="refs/heads/$staging" -f sha="$base" >/dev/null
echo '[]' >"$work/additions"
for file; do
  base64 <"$file" | tr -d '\n' >"$work/contents"
  jq --arg path "$file" --rawfile contents "$work/contents" '. + [{path: $path, contents: $contents}]' \
    "$work/additions" >"$work/next"
  mv "$work/next" "$work/additions"
done
jq -n --arg repo "$repo" --arg branch "$staging" --arg base "$base" --arg headline "$headline" \
  --slurpfile additions "$work/additions" '{
    query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid signature { isValid } } } }",
    variables: {input: {
      branch: {repositoryNameWithOwner: $repo, branchName: $branch},
      expectedHeadOid: $base,
      message: {headline: $headline},
      fileChanges: {additions: $additions[0]}
    }}
  }' >"$work/request"
sha=$(gh api graphql --input "$work/request" \
  --jq '.data.createCommitOnBranch.commit | select(.signature.isValid) | .oid')
[ -n "$sha" ] || {
  echo "GitHub did not return a signed commit" >&2
  exit 1
}

if gh api "repos/$repo/git/ref/heads/$branch" >/dev/null 2>&1; then
  gh api -X PATCH "repos/$repo/git/refs/heads/$branch" -f sha="$sha" -F force=true >/dev/null
else
  gh api "repos/$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$sha" >/dev/null
fi
echo "$sha"
