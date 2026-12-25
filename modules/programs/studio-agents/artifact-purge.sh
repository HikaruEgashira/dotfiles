#!/bin/bash
# hikaevi-personal の Actions artifact のうち、run の中だけで使うものを 1 時間後に消し、アカウント全体の容量上限で run が止まるのを防ぐ
set -euo pipefail
export LC_ALL=C
gh=${PURGE_GH:?}
repo=HikaruEgashira/hikaevi-personal
pace=${PURGE_PACE:-6}
# 後の run、Lambda、rollback が読む artifact。hikaevi の src/usage.ts、src/reconcile.ts、scripts/reconcile-revision.ts、ci.yml の prune-artifacts に対応する
keep='^lambda-arm64$|(^|-)(claude-quota|usage|agent)$|^(repair-transcript|securefix|doctor)-|^(actions-duration-observations|convergence-snapshot)$'

log() { printf '%s %s\n' "$(/bin/date -u +%FT%TZ)" "$*"; }

# 他の作業と API 予算を共有するので、残りが半分を切ったら次の実行に回す。/rate_limit は予算を消費しない
budget_left() {
  [[ $("$gh" api rate_limit -q '.resources.core | .remaining * 2 >= .limit') == true ]]
}

list=$("$gh" api --paginate "repos/$repo/actions/artifacts?per_page=100" \
  -q ".artifacts[] | select((.expired | not) and (.created_at | fromdate) < now - 3600 and (.name | test(\"$keep\") | not)) | .id")
deleted=0 failed=0 deferred=0
for id in $list; do
  [[ $id =~ ^[0-9]+$ ]] || {
    log "unexpected artifact id: $id" >&2
    exit 1
  }
  if ! budget_left; then
    deferred=1
    break
  fi
  # 一覧の取得後に期限切れで消えることがあるので、個別の失敗では止めない
  if "$gh" api -X DELETE "repos/$repo/actions/artifacts/$id" >/dev/null; then
    deleted=$((deleted + 1))
  else
    failed=$((failed + 1))
  fi
  /bin/sleep "$pace"
done
log "deleted=$deleted failed=$failed deferred=$deferred"
((failed == 0 || deleted > 0))
