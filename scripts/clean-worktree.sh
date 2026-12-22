#!/usr/bin/env bash
# clean-worktree.sh — merged / stale (default 7d) な git worktree を一括削除する
#
# 対象: ~/ghq/github.com/*/* の全 main repo に登録された linked worktree
#       (herdr / gh-wt / claude agent worktree / 手動作成を問わない)
#
# 削除条件 (いずれか):
#   merged - branch の PR が merged (gh)、または default branch に取り込み済み
#   stale  - 最終 git 操作から DAYS 日以上経過し、かつ working tree が clean
# locked / detached は残す。ローカル branch は origin の既定 branch に含まれる場合だけ削除する。
set -euo pipefail

GHQ_ROOT="${GHQ_ROOT:-$HOME/ghq/github.com}"
DAYS=7
DRY_RUN=0

usage() {
  echo "usage: $(basename "$0") [-n|--dry-run] [--days N] [--force]"
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case "$1" in
  -n | --dry-run) DRY_RUN=1 ;;
  --days)
    DAYS="$2"
    shift
    ;;
  --force) echo "--force は互換用。未保存の作業は残す" >&2 ;;
  -h | --help) usage ;;
  *)
    echo "unknown option: $1" >&2
    usage 1
    ;;
  esac
  shift
done

[[ $DAYS =~ ^[0-9]+$ ]] || usage 1
NOW=$(date +%s)
THRESHOLD=$((NOW - DAYS * 86400))
HAVE_GH=0
command -v gh >/dev/null && gh auth status >/dev/null 2>&1 && HAVE_GH=1

removed=0 skipped=0

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] $*"
  else
    "$@"
  fi
}

# PR が merged か (gh が使えて remote がある場合のみ判定可)
pr_merged() { # repo branch sha
  [ "$HAVE_GH" -eq 1 ] || return 1
  git -C "$1" remote get-url origin >/dev/null 2>&1 || return 1
  local heads
  heads=$(gh pr list --repo "$(git -C "$1" remote get-url origin)" \
    --head "$2" --state merged --json headRefOid --jq '.[].headRefOid' 2>/dev/null) || return 1
  grep -Fxq -- "$3" <<<"$heads"
}

# default branch に取り込み済みか (squash merge は検出不可 → pr_merged が補完)
locally_merged() { # repo sha
  local def
  def=$(git -C "$1" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null) || return 1
  [[ $def == refs/remotes/origin/* ]] || return 1
  git -C "$1" merge-base --is-ancestor "$2" "$def" 2>/dev/null
}

clean_checkout() {
  local changes flags
  changes=$(git --no-optional-locks -C "$1" status --porcelain --untracked-files=normal --ignored=matching --ignore-submodules=none) || return 1
  [ -z "$changes" ] || return 1
  # assume-unchanged / skip-worktree は変更が status に出ない。
  flags=$(git -C "$1" ls-files -v) || return 1
  ! grep -q '^[a-zS] ' <<<"$flags"
}

# worktree の最終アクティビティ (git 操作で更新される index/HEAD の mtime と commit 時刻の新しい方)
last_activity() { # worktree_path gitdir
  local commit_ts=0 fs_ts=0 f
  commit_ts=$(git -C "$1" log -1 --format=%ct 2>/dev/null) || return 1
  case "$commit_ts" in '' | *[!0-9]*) return 1 ;; esac
  for f in "$2/index" "$2/HEAD"; do
    if [ -e "$f" ]; then
      local m
      m=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || return 1
      case "$m" in '' | *[!0-9]*) return 1 ;; esac
      [ "$m" -gt "$fs_ts" ] && fs_ts=$m
    else
      return 1
    fi
  done
  [ "$commit_ts" -gt "$fs_ts" ] && echo "$commit_ts" || echo "$fs_ts"
}

for repo in "$GHQ_ROOT"/*/*/; do
  repo=${repo%/}
  [ -d "$repo/.git" ] || continue
  main_path=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)

  while IFS= read -r -d '' line; do
    case "$line" in
    worktree\ *)
      wt=${line#worktree }
      branch="" sha="" locked=0
      ;;
    HEAD\ *) sha=${line#HEAD } ;;
    branch\ *) branch=${line#branch refs/heads/} ;;
    locked*) locked=1 ;;
    "")
      [ -n "${wt:-}" ] || continue
      [ "$wt" = "$main_path" ] && {
        wt=""
        continue
      }
      [ -d "$wt" ] || {
        wt=""
        continue
      }

      if [ "$locked" -eq 1 ]; then
        echo "skip   $wt  (locked)"
        skipped=$((skipped + 1))
        wt=""
        continue
      fi

      if [ -z "$branch" ] || [ -z "$sha" ]; then
        echo "skip   $wt  (detached or unknown HEAD)"
        skipped=$((skipped + 1))
        continue
      fi
      reason=""
      if locally_merged "$repo" "$sha" || pr_merged "$repo" "$branch" "$sha"; then
        reason="merged"
      else
        gitdir=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || continue
        activity=$(last_activity "$wt" "$gitdir") || continue
        [ "$activity" -lt "$THRESHOLD" ] && reason="stale(${DAYS}d+)"
      fi
      if [ -z "$reason" ]; then
        wt=""
        continue
      fi

      if ! clean_checkout "$wt"; then
        echo "skip   $wt  ($reason, dirty or unknown)"
        skipped=$((skipped + 1))
        wt=""
        continue
      fi

      [ "$(git -C "$wt" symbolic-ref -q HEAD)" = "refs/heads/$branch" ] || continue
      [ "$(git -C "$repo" rev-parse --verify "refs/heads/$branch")" = "$sha" ] || continue
      echo "remove $wt  ($reason, branch=$branch)"
      if run git -C "$repo" worktree remove "$wt"; then
        if [ "$reason" = merged ] && locally_merged "$repo" "$sha" &&
          checked_out=$(git -C "$repo" for-each-ref --format='%(worktreepath)' "refs/heads/$branch") &&
          [ -z "$checked_out" ]; then
          run git -C "$repo" update-ref -d "refs/heads/$branch" "$sha" || echo "skip   $branch (ref changed)" >&2
        fi
        removed=$((removed + 1))
      fi
      wt=""
      ;;
    esac
  done < <(git -C "$repo" worktree list --porcelain -z)
done

echo "---"
echo "removed=$removed skipped=$skipped$([ "$DRY_RUN" -eq 1 ] && echo ' (dry-run)')"
