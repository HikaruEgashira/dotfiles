#!/usr/bin/env bash
# disk-maintenance.sh — 空き率が TARGET_PCT を下回ったときだけ、失うものの小さい順に回収する
#
# 週次・年齢ベースの掃除は増加に追従しない (週 5GB 増えて 3GB しか消えない)。トリガを
# 空き率に置き、回収できる段を順に試して目標に届いた時点で止める。
# 各段の「失うもの」:
#   1-2 nix    : 古いユーザー世代、未参照 path と重複内容を回収する
#   3   cache  : 再取得できるキャッシュ
#   4-6       : 再取得できる Codex 旧版を回収し、ARTEX、ゴミ箱、Podman は候補だけ報告する
# 空き率に関係なく毎回やること:
#   tombstone  : 旧パスの再取得可能なキャッシュを消し、残りは報告する
#   sizes      : アプリデータの大きさを週次で記録し、前回比の増加を出す
# ladder の外 (手動、SSO セッションが要る):
#   --archive PATH : S3 (GLACIER_IR) へ退避し、size / sha256 を照合してからローカルを消す
set -euo pipefail

TARGET_PCT=${TARGET_PCT:-10}
CACHE_AGE_DAYS=30
TRASH_AGE_DAYS=7
PODMAN_MACHINE=
EMPTY_TRASH=0
PODMAN_PRUNE=0
ARCHIVE_PATH=
DRY_RUN=0

usage() {
  cat >&2 <<USAGE
usage: disk-maintenance.sh [-n|--dry-run] [--days N] [--target PCT] [--podman-machine NAME]
       disk-maintenance.sh [-n|--dry-run] (--archive PATH | --podman-prune | --empty-trash)
  --days N             キャッシュの保持日数 (既定 30)
  --target PCT         目標空き率 % (既定 10、環境変数 TARGET_PCT)
  --empty-trash        ゴミ箱に移してから 7 日以上の項目を削除する
  --podman-prune       停止済みコンテナを含む podman system prune を対話実行する
  --podman-machine N   指定した停止済み podman VM を削除して回収する
  --archive PATH       HOME 配下の PATH を S3 へ退避し、検証後にローカルを消す (環境変数 ARCHIVE_BUCKET 必須)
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
  --empty-trash) EMPTY_TRASH=1 ;;
  --podman-prune) PODMAN_PRUNE=1 ;;
  --podman-machine)
    [[ $2 =~ ^[[:alnum:]][[:alnum:]_.-]*$ ]] || usage 1
    PODMAN_MACHINE="$2"
    shift
    ;;
  --archive)
    ARCHIVE_PATH=${2:?archive path is empty}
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

if ((EMPTY_TRASH + PODMAN_PRUNE + (${#ARCHIVE_PATH} > 0) + (${#PODMAN_MACHINE} > 0) > 1)); then usage 1; fi

if [ -n "$ARCHIVE_PATH" ]; then
  case "${ARCHIVE_BUCKET:-}" in
  '' | */* | *[[:space:]]* | hikae-archive-951872725222)
    echo "ARCHIVE_BUCKET に廃止済みの退避先以外の S3 バケット名を指定してください" >&2
    exit 1
    ;;
  esac
fi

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
)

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
  values=$(bun --no-install --no-env-file --config=/dev/null "$script_dir/resource-audit.ts" --disk-sample)
  read -r available_mib free_pct <<<"$values"
}

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] $*"
    return 0
  fi
  "$@"
}

real_home_dir() {
  local path=$1 parent=$1
  [ -d "$path" ] || return 1
  while [ "$parent" != "$HOME" ]; do
    if [ -L "$parent" ]; then
      echo "==> 保留: $path (symlink: $parent)"
      return 1
    fi
    parent=${parent%/*}
  done
}

remove_legacy_cache() {
  local path=$1
  real_home_dir "$path" || return 0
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
    # リポジトリ内の同名ディレクトリはソースや未追跡ファイルを含み得る。
    echo "==> 保留: $path (pnpm store 候補)"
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

prune_generations() {
  local profile=$1 cutoff=$2 current rows ids
  local -a generations
  [ -L "$profile" ] || return 0
  current=$(readlink "$profile") || return 1
  [[ ${current##*/} =~ ^${profile##*/}-[0-9]+-link$ ]] || return 1
  rows=$(LC_ALL=C nix-env --profile "$profile" --list-generations) || return 1
  # ロールバック中は現行以降の全世代と、現行からさらに戻れる 3 世代を保護する。
  ids=$(awk -v cutoff="$cutoff" -v link="${current##*/}" -v profile="${profile##*/}" '
    $1 !~ /^[0-9]+$/ || $1 <= last || $2 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ { exit 1 }
    NF == 4 && $4 == "(current)" { active = NR; count++ }
    NF != 3 && !(NF == 4 && $4 == "(current)") { exit 1 }
    { last = $1; id[NR] = $1; created[NR] = $2 }
    END {
      if (count != 1 || link != profile "-" id[active] "-link") exit 1
      for (i = 1; i < active - 3; i++) if (created[i] < cutoff) printf "%s ", id[i]
    }
  ' <<<"$rows") || return 1
  [ -n "$ids" ] || return 0
  read -r -a generations <<<"$ids"
  [ "$(readlink "$profile")" = "$current" ] || return 1
  run nix-env --profile "$profile" --delete-generations "${generations[@]}"
}

step_nix_gc() {
  command -v nix-collect-garbage >/dev/null || return 0
  local profiles="$HOME/.local/state/nix/profiles" profile cutoff
  echo "==> nix: 30 日超の generation (現行・直前 3 世代を除く) と未参照 path を回収"
  if real_home_dir "$profiles" && command -v nix-env >/dev/null; then
    cutoff=$(days_ago 30)
    for profile in "$profiles/home-manager" "$profiles/profile"; do
      prune_generations "$profile" "$cutoff" || echo "nix: 世代の回収を保留: $profile" >&2
    done
  fi
  run nix-collect-garbage
}

step_nix_optimise() {
  command -v nix >/dev/null || return 0
  echo "==> nix: 同一内容の hardlink 化"
  run nix store optimise
}

prune() {
  local dir=$1 n
  real_home_dir "$dir" || return 0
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
  if real_home_dir "$uv_cache" && command -v uv >/dev/null; then
    echo "==> uv: 未参照のキャッシュを回収"
    run uv cache prune --offline --no-config --cache-dir "$uv_cache" || echo "uv prune failed: $uv_cache" >&2
  fi
}

codex_selection() {
  local kind=$1 dir=$2 current
  if [ "$kind" = aqua ]; then
    awk '/^[[:space:]]*- name: openai\/codex@/ { sub(/^.*@/, ""); print }' "$HOME/.config/aqua/aqua.yaml"
  else
    current=$(cd -P "$dir/../current" && pwd -P) || return 1
    [ "${current%/*}" = "$(cd -P "$dir" && pwd -P)" ] || return 1
    printf '%s\n' "${current##*/}"
  fi
}

codex_available() {
  local version=$1 asset=$2
  local endpoint="repos/openai/codex/releases/tags/rust-v$version"
  if gh auth status --hostname github.com >/dev/null 2>&1; then
    gh api --hostname github.com "$endpoint"
  else
    curl -qfsS --max-time 15 "https://api.github.com/$endpoint"
  fi |
    jq -er --arg tag "rust-v$version" --arg asset "$asset" '
      select(.tag_name == $tag and .draft == false) | .assets[] |
      select(.name == $asset and .state == "uploaded" and .size > 0) |
      .digest | select(test("^sha256:[0-9a-f]{64}$"))
    '
}

codex_unused() {
  local output status=0
  # lsof +D は該当なしでも 1 を返す。警告や部分的な結果があれば使用中と同様に残す。
  output=$(lsof -nP -Fn +D "$1" 2>&1) || status=$?
  [ "$status" -eq 1 ] && [ -z "$output" ]
}

codex_package() {
  local kind=$1 rel=$2 name version target platform package asset
  name=${rel##*/}
  if [ "$kind" = aqua ]; then
    case "$name" in
    codex-*-darwin-arm64.tgz)
      target=aarch64-apple-darwin
      platform=darwin-arm64
      ;;
    codex-*-linux-x64.tgz)
      target=x86_64-unknown-linux-musl
      platform=linux-x64
      ;;
    *) return 1 ;;
    esac
    version=${name#codex-}
    version=${version%-"$platform".tgz}
    package="$rel/package/vendor/$target"
    asset="codex-npm-$platform-$version.tgz"
  else
    version=${name%%-*}
    target=${name#*-}
    case "$target" in
    aarch64-apple-darwin | x86_64-apple-darwin | aarch64-unknown-linux-musl | x86_64-unknown-linux-musl) ;;
    *) return 1 ;;
    esac
    package=$rel
    asset="codex-package-$target.tar.gz"
  fi
  [[ $version =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] || return 1
  real_home_dir "$package/bin" >/dev/null || return 1
  [ -f "$package/bin/codex" ] && [ -x "$package/bin/codex" ] && [ ! -L "$package/bin/codex" ] || return 1
  [ -f "$package/codex-package.json" ] && [ ! -L "$package/codex-package.json" ] || return 1
  jq -e --arg v "$version" --arg t "$target" '
    .version == $v and .target == $t and .variant == "codex" and .entrypoint == "bin/codex"
  ' "$package/codex-package.json" >/dev/null 2>&1 || return 1
  printf '%s %s %s\n' "$version" "$asset" "$name"
}

prune_codex() {
  local kind=$1 dir=$2 selected previous='' rel name version asset digest row rows='' sorted
  local active=0 keep='' found=0
  real_home_dir "$dir" || return 0
  selected=$(codex_selection "$kind" "$dir" 2>/dev/null) || selected=''
  if [ "$kind" = standalone ] && [ -f "$dir/../selection-history" ]; then
    previous=$(sed -n '2p' "$dir/../selection-history") || return 0
  fi
  for rel in "$dir"/*; do
    real_home_dir "$rel" || continue
    if row=$(codex_package "$kind" "$rel"); then
      rows+="$row"$'\n'
      if [ "${rel##*/}" = "$selected" ] || { [ "$kind" = aqua ] && [ "${row%% *}" = "$selected" ]; }; then found=1; fi
    elif [ "${rel##*/}" != "$selected" ]; then
      echo "  回収候補: $rel (版を判定できない)"
    fi
  done
  [ -n "$rows" ] || return 0
  # 現行より新しい版と、復帰できる直前の版を残す。選択中の版が一覧にない場合も削除しない。
  sorted=$(printf '%s' "$rows" | sort -t. -k1,1nr -k2,2nr -k3,3nr) || return 0
  while read -r version asset name; do
    rel="$dir/$name"
    if [ "$found" -eq 0 ]; then
      echo "  回収候補: $rel (現行版を確認できない)"
      continue
    fi
    if [ "$name" = "$selected" ] || { [ "$kind" = aqua ] && [ "$version" = "$selected" ]; }; then
      active=1
      continue
    fi
    [ "$active" -eq 1 ] || continue
    if [ -z "$keep" ]; then keep=$version; fi
    [ "$version" != "$keep" ] && [ "$name" != "$previous" ] || continue
    if ! digest=$(codex_available "$version" "$asset"); then
      echo "  回収候補: $rel (同じ配布物を確認できない)"
      continue
    fi
    if ! real_home_dir "$rel" || ! codex_unused "$rel" || [ "$(codex_selection "$kind" "$dir")" != "$selected" ]; then
      echo "  保留: $rel (使用中または判定不能)"
      continue
    fi
    echo "  Codex: $asset $digest"
    run rm -rf -- "$rel"
  done <<<"$sorted"
}

step_codex_releases() {
  echo "==> codex: 再取得できる旧版"
  prune_codex standalone "$HOME/.codex/packages/standalone/releases"
  prune_codex aqua "$HOME/.local/share/aquaproj-aqua/pkgs/http/registry.npmjs.org/@openai/codex/-"
}

step_artex() {
  local dir
  for dir in "$HOME/.local/share/artex/"{import,backups,deploy-staging}; do
    real_home_dir "$dir" || continue
    echo "  [archive candidate] $dir — --archive PATH"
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
    if [ "$EMPTY_TRASH" -eq 1 ] && [ "$DRY_RUN" -eq 0 ]; then
      rm -rf -- "$item" || echo "trash: 削除失敗: $item" >&2
    fi
  done < <(find "$trash" -mindepth 1 -maxdepth 1 \( -type d -o \( -type f -links 1 \) \) -print0 2>/dev/null)
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] ~/.Trash ($count items)"
  elif [ "$EMPTY_TRASH" -eq 0 ] && [ "$count" -gt 0 ]; then
    echo "  回収候補: ~/.Trash ($count items) — --empty-trash"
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
  # dangling でもローカルでのみビルドした image がある。
  echo "==> podman: 回収候補 (手動: --podman-prune)"
  podman images --filter dangling=true --format '  image {{.ID}}' || echo "podman: image 一覧を取得できない" >&2
  podman ps -a --filter status=exited --filter status=created --format '  container {{.Names}} ({{.Status}})' || echo "podman: container 一覧を取得できない" >&2
  while IFS='|' read -r name last disk; do
    name=${name%\*}
    [ -n "$name" ] && [ "$name" != "$PODMAN_MACHINE" ] || continue
    info=$(podman machine inspect --format '{{.State}}' "$name" 2>/dev/null) || continue
    [ "$info" = stopped ] || continue
    echo "  回収候補: podman machine $name (${disk}, 最終起動 ${last}) — --podman-machine $name"
  done < <(podman machine list --format '{{.Name}}|{{.LastUp}}|{{.DiskSize}}' 2>/dev/null)
}

pack_directory() {
  tar -cf - -C "${1%/*}" -- "${1##*/}" | zstd -qc
}

archive() { # path
  local src=$1 key payload size sha remote home parent actual
  while [[ $src == */ && $src != / ]]; do src=${src%/}; done
  if [[ $src == *$'\n'* || -L $src || ! (-f $src || -d $src) ]]; then
    echo "通常ファイルまたはディレクトリを指定: $src" >&2
    exit 1
  fi
  home=$(cd -P -- "$HOME" && pwd -P)
  parent=$(cd -P -- "$(dirname -- "$src")" && pwd -P)
  src=$parent/${src##*/}
  if [[ $src != "$home"/* || $src == */. || $src == */.. || $src == */ ]]; then
    echo "HOME 配下のみ退避できる: $src" >&2
    exit 1
  fi
  key=$(hostname -s | tr "[:upper:]" "[:lower:]")/${src#"$home"/}
  [ -d "$src" ] && key=$key.tar.zst
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] $1 ($(du -sh "$src" | cut -f1)) -> s3://$ARCHIVE_BUCKET/$key"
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
    archive_tmp=$(mktemp)
    trap 'rm -f -- "$archive_tmp"' EXIT
    payload=$archive_tmp
    echo "==> tar: $src"
    pack_directory "$src" >"$payload"
    zstd -dc "$payload" | tar -tf - >/dev/null
  else
    payload=$src
  fi
  size=$(wc -c <"$payload" | tr -d ' ')
  sha=$(shasum -a 256 <"$payload" | cut -d' ' -f1)
  echo "==> upload: s3://$ARCHIVE_BUCKET/$key ($((size / 1048576))MiB, sha256 $sha)"
  aws s3 cp "$payload" "s3://$ARCHIVE_BUCKET/$key" --storage-class GLACIER_IR --metadata "sha256=$sha"
  remote=$(aws s3api head-object --bucket "$ARCHIVE_BUCKET" --key "$key" --query '[ContentLength, Metadata.sha256]' --output text)
  [ "$remote" = "$size"$'\t'"$sha" ] || {
    echo "検証失敗 (ローカルは残す): local=$size $sha remote=$remote" >&2
    exit 1
  }
  # metadata は送信者の自己申告なので、保存された内容と転送後の元データも照合する。
  actual=$(aws s3 cp "s3://$ARCHIVE_BUCKET/$key" - | shasum -a 256 | cut -d' ' -f1)
  [ "$actual" = "$sha" ] || {
    echo "S3 本体の検証失敗: $src" >&2
    exit 1
  }
  [ ! -L "$src" ] || exit 1
  if [ "$payload" = "$src" ]; then
    [ -f "$src" ] || exit 1
    actual=$(shasum -a 256 <"$src" | cut -d' ' -f1)
  else
    [ -d "$src" ] || exit 1
    actual=$(pack_directory "$src" | shasum -a 256 | cut -d' ' -f1)
  fi
  [ "$actual" = "$sha" ] || {
    echo "退避中に変更されたため残す: $src" >&2
    exit 1
  }
  if [ "$payload" = "$src" ]; then
    rm -f -- "$src"
  else
    rm -rf -- "$src"
  fi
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
  script=${GHQ_CLEAN_SCRIPT:-$script_dir/ghq-clean.ts}
  local -a runner=("$script")
  [ -n "${GHQ_CLEAN_SCRIPT:-}" ] || runner=(bun --no-install --no-env-file --config=/dev/null "$script")
  [ -f "$script" ] || {
    echo "ghq clone report unavailable: $script missing" >&2
    return 0
  }
  echo "==> ghq: clone retention inventory (dry-run)"
  if ! "${runner[@]}" --dry-run; then
    echo "ghq clone report failed; no clone removal was attempted" >&2
  fi
}

if [ "$PODMAN_PRUNE" -eq 1 ]; then
  run podman system prune
  exit 0
fi
if [ "$EMPTY_TRASH" -eq 1 ]; then
  step_trash
  exit 0
fi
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

for step in nix_gc nix_optimise caches codex_releases artex trash podman; do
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
