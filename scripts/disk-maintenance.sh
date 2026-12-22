#!/usr/bin/env bash
# disk-maintenance.sh — 空き率が TARGET_PCT を下回ったときだけ、失うものの小さい順に回収する
#
# 週次・年齢ベースの掃除は増加に追従しない (週 5GB 増えて 3GB しか消えない)。トリガを
# 空き率に置き、回収できる段を順に試して目標に届いた時点で止める。
# 各段の「失うもの」:
#   1-2 nix    : 古い generation と未参照 path、重複内容。再ビルドで戻る
#   3   cache  : 再取得できるキャッシュ
#   4   codex  : current 以外の Codex CLI release。auto-update が戻す
#   4b  artex  : deploy 世代 (backups/ deploy-staging/) の新しい ARTEX_KEEP 個以外。直前世代へ戻せれば足りる
#   5   trash  : 7 日以上放置されたゴミ箱
#   6   podman : 未使用 image/container、--podman-machine で明示した停止済み VM
# 空き率に関係なく毎回やること:
#   tombstone  : 旧パスの再取得可能なキャッシュを消し、残りは報告する
#   sizes      : アプリデータの大きさを週次で記録し、前回比の増加を出す
# ladder の外 (手動、SSO セッションが要る):
#   --archive PATH : S3 (GLACIER_IR) へ退避し、size / sha256 を照合してからローカルを消す
set -euo pipefail

TARGET_PCT=${TARGET_PCT:-10}
CACHE_AGE_DAYS=30
TRASH_AGE_DAYS=7
ARCHIVE_BUCKET=${ARCHIVE_BUCKET:-hikae-archive-951872725222}
PODMAN_MACHINE=
ARCHIVE_PATH=
DRY_RUN=0

usage() {
  cat >&2 <<USAGE
usage: disk-maintenance.sh [-n|--dry-run] [--days N] [--target PCT] [--podman-machine NAME]
       disk-maintenance.sh [-n|--dry-run] --archive PATH
  --days N             キャッシュと nix generation の保持日数 (既定 30)
  --target PCT         目標空き率 % (既定 10、環境変数 TARGET_PCT)
  --podman-machine N   指定した停止済み podman VM を削除して回収する
  --archive PATH       HOME 配下の PATH を s3://$ARCHIVE_BUCKET へ退避し、検証後にローカルを消す (環境変数 ARCHIVE_BUCKET)
USAGE
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case "$1" in
  -n | --dry-run) DRY_RUN=1 ;;
  --days)
    CACHE_AGE_DAYS="$2"
    shift
    ;;
  --target)
    TARGET_PCT="$2"
    shift
    ;;
  --podman-machine)
    PODMAN_MACHINE="$2"
    shift
    ;;
  --archive)
    ARCHIVE_PATH="$2"
    shift
    ;;
  -h | --help) usage ;;
  *)
    echo "unknown option: $1" >&2
    usage 1
    ;;
  esac
  shift
done

for n in "$CACHE_AGE_DAYS" "$TARGET_PCT"; do
  case "$n" in
  '' | *[!0-9]*)
    echo "正の整数を期待: $n" >&2
    exit 1
    ;;
  esac
done

CACHES=(
  "$HOME/.cache/npm"
  "$HOME/.cache/pnpm"
  "$HOME/.cache/node"
  "$HOME/.cache/puppeteer"
  "$HOME/.cache/codex-runtimes"
  "$HOME/Library/Caches/pip"
  "$HOME/Library/Caches/pnpm"
  "$HOME/Library/Caches/bun"
  "$HOME/Library/Caches/node-gyp"
  "$HOME/Library/Caches/com.openai.codex/org.sparkle-project.Sparkle"
  "$HOME/.local/share/artex/import" # 取り込み済みの残骸。元データから再取り込みできる
)

# artex/ (server の data dir) と pg/ は消さない。世代 dir だけ新しい順に残す
ARTEX_GENERATION_DIRS=(
  "$HOME/.local/share/artex/backups"
  "$HOME/.local/share/artex/deploy-staging"
)
ARTEX_KEEP=2

SIZES_TSV=$HOME/.local/state/disk-maintenance/sizes.tsv
SIZES_INTERVAL_DAYS=7
# pg は削除せず記録だけ。Documents/Codex は --archive の判断材料
WATCHED=(
  "$HOME/.local/share/artex"
  "$HOME/.local/share/containers"
  "$HOME/Documents/Codex"
  "$HOME/.omlx/models"
  "$HOME/.omlx/cache"
)

days_ago() { # N -> YYYY-MM-DD
  if date --version >/dev/null 2>&1; then
    date -d "$1 days ago" +%F
  else
    date -v-"$1"d +%F
  fi
}

# sandbox が ~/.local/share/pnpm に書けなかったとき pnpm が黙って上位 dir へ落とす store。再 fetch できる
pnpm_fallback_stores() {
  [ -d "$HOME/ghq" ] || return 0
  find "$HOME/ghq" -maxdepth 5 -type d -name .pnpm-store -prune -print0 2>/dev/null
}

measure_disk() {
  local values
  values=$(python3 -I "$script_dir/resource-audit.py" --disk-sample)
  read -r available_mib free_pct <<<"$values"
}

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] $*"
    return 0
  fi
  "$@"
}

remove_legacy_cache() {
  local path=$1 parent=$1
  [ -d "$path" ] || return 0
  while [ "$parent" != "$HOME" ]; do
    if [ -L "$parent" ]; then
      echo "==> 保留: $path (symlink: $parent)"
      return 0
    fi
    parent=${parent%/*}
  done
  echo "==> tombstone: $path"
  # Go の読み取り専用ディレクトリだけ書き込み可能にし、リンク先や共有ファイルの権限は変えない。
  if [ "$path" = "$HOME/go/pkg/mod" ]; then
    run find "$path" -type d -exec chmod u+w {} +
  fi
  run rm -rf "$path"
}

step_tombstones() {
  local path
  remove_legacy_cache "$HOME/go/pkg/mod"
  remove_legacy_cache "$HOME/Library/pnpm/store"
  remove_legacy_cache "$HOME/.cache/mise"
  while IFS= read -r -d '' path; do
    remove_legacy_cache "$path"
  done < <(pnpm_fallback_stores)
  for path in "$HOME/go" "$HOME/Library/pnpm" "$HOME/.local/share/mise" "$HOME/.config/mise" "$HOME/.local/state/mise" "$HOME/.cache/mise"; do
    [ -e "$path" ] || [ -L "$path" ] || continue
    echo "==> 保留: $path (旧パスを確認)"
  done
}

record_sizes() {
  local today row prev cur name size prior i
  today=$(date +%F)
  [ -f "$SIZES_TSV" ] && prev=$(tail -n 1 "$SIZES_TSV") || prev=
  row=$today
  for name in "${WATCHED[@]}"; do
    # 読めない file があると du は合計を出した上で非 0 になるので、終了値ではなく出力の有無で判断する
    size=$(du -sk "$name" 2>/dev/null | cut -f1 || true)
    row+=$'\t'${size:-NA}
  done
  echo "==> sizes: $(printf '%s' "$row" | tr '\t' ' ') (KiB; artex containers Documents/Codex oMLX/models oMLX/cache)"
  if [ -n "$prev" ]; then
    IFS=$'\t' read -r -a prev <<<"$prev"
    IFS=$'\t' read -r -a cur <<<"$row"
    for i in "${!WATCHED[@]}"; do
      prior=${prev[i + 1]:-NA}
      [[ ${cur[i + 1]} =~ ^[0-9]+$ && $prior =~ ^[0-9]+$ ]] || continue
      [ "${cur[i + 1]}" -gt "$prior" ] || continue
      echo "  増加: ${WATCHED[i]} ${prev[i + 1]:-0} -> ${cur[i + 1]} KiB (前回 ${prev[0]})"
    done
  fi
  [ "$DRY_RUN" -eq 1 ] && return 0
  # 6h 毎の起動で週次の記録に揃える
  if [ -n "${prev[0]}" ] && [[ ${prev[0]} > $(days_ago "$SIZES_INTERVAL_DAYS") ]]; then
    return 0
  fi
  mkdir -p "$(dirname "$SIZES_TSV")"
  printf '%s\n' "$row" >>"$SIZES_TSV"
}

step_nix_gc() {
  command -v nix-collect-garbage >/dev/null || return 0
  echo "==> nix: ${CACHE_AGE_DAYS}d より古い generation と未参照 path の回収"
  run nix-collect-garbage --delete-older-than "${CACHE_AGE_DAYS}d"
}

step_nix_optimise() {
  command -v nix >/dev/null || return 0
  echo "==> nix: 同一内容の hardlink 化"
  run nix store optimise
}

prune() { # dir age_days
  local dir=$1 n
  [ -d "$dir" ] || return 0
  if [ "$DRY_RUN" -eq 1 ]; then
    n=$(find "$dir" -type f -mtime "+$CACHE_AGE_DAYS" 2>/dev/null | wc -l | tr -d ' ')
    [ "$n" -gt 0 ] && echo "  [dry-run] $dir ($n files)"
    return 0
  fi
  n=$(find "$dir" -type f -mtime "+$CACHE_AGE_DAYS" -print -delete 2>/dev/null | wc -l | tr -d ' ')
  [ "$n" -gt 0 ] || return 0
  find "$dir" -mindepth 1 -type d -empty -delete 2>/dev/null || true
  echo "  prune $dir ($n files)"
}

step_caches() {
  echo "==> cache: ${CACHE_AGE_DAYS}d 触られていないファイル"
  local dir uv_cache=$HOME/.cache/uv
  for dir in "${CACHES[@]}"; do prune "$dir"; done
  if [ -d "$uv_cache" ] && [ ! -L "$uv_cache" ] && command -v uv >/dev/null; then
    echo "==> uv: 未参照のキャッシュを回収"
    run uv cache prune --offline --no-config --cache-dir "$uv_cache" || echo "uv prune failed: $uv_cache" >&2
  fi
}

step_codex_releases() {
  local dir=$HOME/.codex/packages/standalone current rel
  [ -L "$dir/current" ] || return 0
  echo "==> codex: current 以外の standalone release"
  current=$(readlink "$dir/current")
  case "$current" in
  /*) ;;
  *) current="$dir/$current" ;;
  esac
  current=$(cd "$current" && pwd -P)
  for rel in "$dir"/releases/*; do
    [ -d "$rel" ] || continue
    [ "$(cd "$rel" && pwd -P)" != "$current" ] || continue
    run rm -rf "$rel"
  done
}

step_artex_generations() {
  local dir gen n
  echo "==> artex: 新しい ${ARTEX_KEEP} 世代以外の deploy 残骸"
  for dir in "${ARTEX_GENERATION_DIRS[@]}"; do
    [ -d "$dir" ] || continue
    n=0
    # mtime 降順 (ls -t は BSD / GNU 共通)。世代 dir 名は commit hash / 日時で空白を含まず、ls の word split で足りる
    # shellcheck disable=SC2045
    for gen in $(ls -1dt "$dir"/*/ 2>/dev/null); do
      gen=${gen%/}
      n=$((n + 1))
      [ "$n" -gt "$ARTEX_KEEP" ] || continue
      run rm -rf "$gen"
    done
  done
}

report_codex_workspaces() {
  local cutoff dir name size
  cutoff=$(days_ago 30)
  for dir in "$HOME/Documents/Codex/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]; do
    [ -d "$dir" ] || continue
    name=${dir##*/}
    [[ $name < $cutoff ]] || continue
    size=$(du -sh "$dir" 2>/dev/null | cut -f1)
    printf '  [archive candidate: older than 30d] %s  %s\n' "$size" "$dir"
  done
}

trash_added_at() {
  /usr/bin/osascript -l JavaScript - "$1" 2>/dev/null <<'JS'
ObjC.import("Foundation");
function run(argv) {
  const url = $.NSURL.fileURLWithPath(argv[0]);
  const added = Ref();
  if (url.getResourceValueForKeyError(added, $.NSURLAddedToDirectoryDateKey, null) && added[0])
    return Math.ceil(added[0].timeIntervalSince1970);
}
JS
}

step_trash() {
  local trash="$HOME/.Trash" cutoff item added count=0
  echo "==> trash: ゴミ箱に移してから ${TRASH_AGE_DAYS}d 以上の項目"
  [ -d "$trash" ] && [ ! -L "$trash" ] || return 0
  cutoff=$(date +%s) || return 0
  cutoff=$((cutoff - TRASH_AGE_DAYS * 86400))
  # ハードリンクの追加日時は信頼できず、更新日時はゴミ箱へ移しても変わらない。
  while IFS= read -r -d '' item; do
    added=$(trash_added_at "$item") || continue
    [[ $added =~ ^[1-9][0-9]{0,9}$ ]] && [ "$added" -le "$cutoff" ] || continue
    count=$((count + 1))
    if [ "$DRY_RUN" -eq 0 ]; then
      rm -rf -- "$item" || echo "trash: 削除失敗: $item" >&2
    fi
  done < <(find "$trash" -mindepth 1 -maxdepth 1 \( -type d -o \( -type f -links 1 \) \) -print0 2>/dev/null)
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] ~/.Trash ($count items)"
  fi
}

step_podman() {
  command -v podman >/dev/null || return 0
  local name last disk info
  if [ -n "$PODMAN_MACHINE" ]; then
    info=$(podman machine inspect --format '{{.State}}' "$PODMAN_MACHINE") || return 1
    if [ "$info" != stopped ]; then
      echo "podman: machine $PODMAN_MACHINE は停止済みと確認できないため削除しない" >&2
      return 1
    fi
    echo "==> podman: stopped machine $PODMAN_MACHINE を削除 (VM 内のデータも失われる)"
    run podman machine rm --force "$PODMAN_MACHINE"
  fi
  echo "==> podman: 未使用 image / 停止 container"
  # machine が停止中は socket に繋がらないので prune の失敗で止めない
  run podman system prune -f || echo "podman: 接続できないので system prune を飛ばす" >&2
  while IFS='|' read -r name last disk; do
    name=${name%\*}
    [ -n "$name" ] && [ "$name" != "$PODMAN_MACHINE" ] || continue
    info=$(podman machine inspect --format '{{.State}}' "$name" 2>/dev/null) || continue
    [ "$info" = stopped ] || continue
    echo "  回収候補: podman machine $name (${disk}, 最終起動 ${last}) — --podman-machine $name"
  done < <(podman machine list --format '{{.Name}}|{{.LastUp}}|{{.DiskSize}}' 2>/dev/null)
}

archive() { # path
  local src=$1 key payload tmp='' size sha remote
  [ -e "$src" ] || {
    echo "存在しない: $src" >&2
    exit 1
  }
  src=$(cd "$(dirname "$src")" && pwd)/$(basename "$src")
  # key を HOME 相対にするため HOME 外は受けない
  case "$src" in "$HOME"/*) ;; *)
    echo "HOME 配下のみ退避できる: $src" >&2
    exit 1
    ;;
  esac
  key=$(hostname -s | tr "[:upper:]" "[:lower:]")/${src#"$HOME"/}
  [ -d "$src" ] && key=$key.tar.zst
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] $src ($(du -sh "$src" | cut -f1)) -> s3://$ARCHIVE_BUCKET/$key"
    return 0
  fi
  command -v aws >/dev/null || {
    echo "aws が無い" >&2
    exit 1
  }
  aws sts get-caller-identity >/dev/null 2>&1 || {
    echo "AWS SSO セッションが無い: aws sso login" >&2
    exit 1
  }
  if [ -d "$src" ]; then
    tmp=$(mktemp -d)
    payload=$tmp/$(basename "$src").tar.zst
    echo "==> tar: $src"
    tar --zstd -cf "$payload" -C "$(dirname "$src")" "$(basename "$src")"
  else
    payload=$src
  fi
  size=$(wc -c <"$payload" | tr -d ' ')
  sha=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  echo "==> upload: s3://$ARCHIVE_BUCKET/$key ($((size / 1048576))MiB, sha256 $sha)"
  aws s3 cp "$payload" "s3://$ARCHIVE_BUCKET/$key" --storage-class GLACIER_IR --metadata "sha256=$sha"
  remote=$(aws s3api head-object --bucket "$ARCHIVE_BUCKET" --key "$key" --query '[ContentLength, Metadata.sha256]' --output text)
  [ "$remote" = "$size"$'\t'"$sha" ] || {
    echo "検証失敗 (ローカルは残す): local=$size $sha remote=$remote" >&2
    exit 1
  }
  rm -rf "$src"
  [ -z "$tmp" ] || rm -rf "$tmp"
  echo "==> archived: $src -> s3://$ARCHIVE_BUCKET/$key"
}

report_candidates() {
  echo "!! 目標空き率 ${TARGET_PCT}% に届いていない。判断が要る候補:" >&2
  local staged odd
  # staged 更新が無い Mac では du が失敗し、pipefail + errexit で report が途中で止まる
  staged=$(du -sh /System/Volumes/Preboot/*/cryptex1/proposed 2>/dev/null | cut -f1 || true)
  [ -z "$staged" ] || echo "  $staged  適用待ち macOS 更新 (Preboot)。sudo softwareupdate で適用: docs/operations.md 7.1" >&2
  odd=$HOME/Documents/Codex
  [ -e "$odd" ] && echo "  $(du -sh "$odd" 2>/dev/null | cut -f1)  $odd — $0 --archive <path> で S3 へ退避: docs/operations.md 7.2" >&2
  report_codex_workspaces >&2
  # HOME を package dir に差し替えた検証の残骸。repo の gitignore 対象なので削除は repo 側の clean 手順
  [ -d "$HOME/ghq" ] && find "$HOME/ghq" -maxdepth 6 -type d -path '*/packages/*/.local' -prune 2>/dev/null |
    while read -r odd; do
      echo "  $(du -sh "$odd" 2>/dev/null | cut -f1)  $odd — repo 側の clean 手順で消す (gitignore 済み)" >&2
    done
}

report_ghq_candidates() {
  local script
  script=${GHQ_CLEAN_SCRIPT:-$script_dir/ghq-clean.py}
  [ -x "$script" ] || {
    echo "ghq clone report unavailable: $script is not executable" >&2
    return 0
  }
  echo "==> ghq: clone retention inventory (dry-run)"
  if ! "$script" --dry-run; then
    echo "ghq clone report failed; no clone removal was attempted" >&2
  fi
}

if [ -n "$ARCHIVE_PATH" ]; then
  archive "$ARCHIVE_PATH"
  exit 0
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
measure_disk
echo "start: 空き ${free_pct}% (${available_mib}MiB)"
report_ghq_candidates
step_tombstones
record_sizes

measure_disk
if [ "$free_pct" -ge "$TARGET_PCT" ]; then
  echo "空き率が目標以上なので何もしない"
  [ "$DRY_RUN" -eq 1 ] && report_codex_workspaces
  exit 0
fi

for step in nix_gc nix_optimise caches codex_releases artex_generations trash podman; do
  [ "$free_pct" -lt "$TARGET_PCT" ] || break
  before=$available_mib
  "step_$step"
  measure_disk
  echo "  -> $step: $((available_mib - before))MiB 増 (空き ${available_mib}MiB)"
done

echo "---"
if [ "$free_pct" -lt "$TARGET_PCT" ]; then
  report_candidates
  exit 1
fi
summary="空き ${free_pct}% (${available_mib}MiB)"
[ "$DRY_RUN" -eq 0 ] || summary+=" (dry-run)"
echo "$summary"
