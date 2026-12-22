#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" GHQ_ROOT="$tmp/ghq" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_DATE=2000-01-01T00:00:00Z GIT_COMMITTER_DATE=2000-01-01T00:00:00Z
repo=$GHQ_ROOT/owner/repo
mkdir -p "$repo" "$HOME" "$tmp/bin"
git init -q -b main "$repo"
git -C "$repo" config user.name Fixture
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" remote add origin https://github.com/fixture/repo
echo original >"$repo/data"
echo ignored >"$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" commit -qm base
base=$(git -C "$repo" rev-parse HEAD)
export MOCK_MERGED_SHA="$base"
git -C "$repo" update-ref refs/remotes/origin/main "$base"
git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
cat >"$tmp/bin/gh" <<'SH'
#!/bin/sh
case "$1 $2" in
  'auth status') exit 0 ;;
  'pr list') echo "$MOCK_MERGED_SHA" ;;
  *) exit 1 ;;
esac
SH
export FIXTURE_GIT
FIXTURE_GIT=$(command -v git)
cat >"$tmp/bin/git" <<'SH'
#!/bin/sh
case "$*" in
  *"failed status "*) exit 1 ;;
  *"worktree prune"*) touch "$HOME/pruned"; exit 1 ;;
esac
exec "$FIXTURE_GIT" "$@"
SH
chmod +x "$tmp/bin/gh" "$tmp/bin/git"
export PATH="$tmp/bin:$PATH"

age() {
  local gd
  gd=$(git -C "$1" rev-parse --absolute-git-dir)
  touch -t 200001010000 "$gd/HEAD" "$gd/index"
}
for branch in merged reused unpushed dirty staged untracked ignored hidden failed locked; do
  wt=$tmp/$branch
  git -C "$repo" worktree add -q -b "$branch" "$wt"
  case "$branch" in
  merged) continue ;;
  locked)
    git -C "$repo" worktree lock "$wt"
    continue
    ;;
  esac
  echo "$branch" >"$wt/data"
  git -C "$wt" commit -qam "$branch"
  case "$branch" in
  reused) continue ;;
  unpushed) tip=$(git -C "$wt" rev-parse HEAD) ;;
  dirty) echo pending >"$wt/data" ;;
  staged)
    echo pending >"$wt/data"
    git -C "$wt" add data
    ;;
  untracked | ignored) echo pending >"$wt/$branch" ;;
  hidden)
    git -C "$wt" update-index --assume-unchanged data
    echo pending >"$wt/data"
    ;;
  esac
  age "$wt"
done
git -C "$repo" worktree add -q --detach "$tmp/detached"
git -C "$tmp/detached" commit --allow-empty -qm unique
detached=$(git -C "$tmp/detached" rev-parse HEAD)
age "$tmp/detached"
bash "$root/scripts/clean-worktree.sh" --dry-run
[ -d "$tmp/merged" ] && [ -d "$tmp/unpushed" ] || exit 1
bash "$root/scripts/clean-worktree.sh"
bash "$root/scripts/clean-worktree.sh" --force
[ ! -e "$HOME/pruned" ]
[ ! -e "$tmp/merged" ]
if git -C "$repo" show-ref --verify --quiet refs/heads/merged; then exit 1; fi
[ ! -e "$tmp/unpushed" ]
[ "$(git -C "$repo" rev-parse unpushed)" = "$tip" ]
[ "$(git -C "$repo" show unpushed:data)" = unpushed ]
[ "$(git -C "$tmp/detached" rev-parse HEAD)" = "$detached" ]
for branch in reused failed locked; do [ -d "$tmp/$branch" ]; done
for branch in dirty staged hidden; do [ "$(cat "$tmp/$branch/data")" = pending ]; done
for branch in untracked ignored; do [ "$(cat "$tmp/$branch/$branch")" = pending ]; done
echo "OK: worktree recovery"
