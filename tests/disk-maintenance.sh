#!/usr/bin/env bash
# disk-maintenance.sh が「空き率が目標を下回ったときだけ ladder を回し、古いキャッシュだけ消す」ことを固定する
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script="$root/scripts/disk-maintenance.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

export HOME="$tmp/home"
mkdir -p "$HOME/.cache/npm/pkg" "$HOME/Library/Caches/pip"
releases="$HOME/.codex/packages/standalone/releases"
codex_workspaces="$HOME/Documents/Codex"
mkdir -p "$releases/old" "$releases/current" "$codex_workspaces/2000-01-01" "$codex_workspaces/2999-01-01"
ln -s releases/current "$HOME/.codex/packages/standalone/current"
touch -t 202001010000 "$HOME/.cache/npm/old.tgz" "$HOME/Library/Caches/pip/old.whl"
mkdir -p "$HOME/.cache/uv"
mkdir -p "$tmp/redirected-cache/node-gyp"
touch -t 202001010000 "$tmp/redirected-cache/node-gyp/unique"
ln -s "$tmp/redirected-cache/node-gyp" "$HOME/Library/Caches/node-gyp"
touch -t 202001010000 "$HOME/.cache/uv/in-use"
echo fresh >"$HOME/.cache/npm/fresh.tgz"
artex="$HOME/.local/share/artex"
mkdir -p "$artex/import" "$artex/pg" "$HOME/.local/share/containers"
echo old >"$artex/import/old.tar.zst"
touch -t 202001010000 "$artex/import/old.tar.zst"
echo fresh >"$artex/import/fresh.tar.zst"
echo data >"$artex/pg/base"
touch -t 202001010000 "$artex/pg/base"
mkdir -p "$artex/backups/deploy-a" "$artex/backups/deploy-b" "$artex/backups/deploy-c" "$artex/deploy-staging/c1"
touch -t 202001010000 "$artex/backups/deploy-a"
touch -t 202101010000 "$artex/backups/deploy-b"
touch -t 202201010000 "$artex/backups/deploy-c"
repo="$HOME/ghq/github.com/owner/repo"
mkdir -p "$repo/.pnpm-store/v3" "$repo/packages/web/.local/share" "$HOME/ghq/.pnpm-store"
sizes="$HOME/.local/state/disk-maintenance/sizes.tsv"

mkdir -p "$tmp/bin"
cat >"$tmp/bin/nix-collect-garbage" <<'EOF'
#!/bin/sh
printf 'gc %s\n' "$*" >>"$DISK_MAINT_TEST_GC_LOG"
EOF
cat >"$tmp/bin/nix" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$DISK_MAINT_TEST_NIX_LOG"
EOF
cat >"$tmp/bin/podman" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$DISK_MAINT_TEST_PODMAN_LOG"
case "$1 $2" in
  'images --filter') echo 'image local-only' ;;
  'ps -a') echo 'container stopped-work' ;;
  'machine list') printf '%s\n' 'old*|2000-01-01|12GB' 'live|2000-01-01|8GB' 'unknown|never|4GB' ;;
  'machine inspect')
    case "$5" in
      old) echo stopped ;;
      live) echo running ;;
      *) exit 1 ;;
    esac ;;
esac
EOF
cat >"$tmp/bin/uv" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$DISK_MAINT_TEST_UV_LOG"
EOF
chmod +x "$tmp/bin/nix-collect-garbage" "$tmp/bin/nix" "$tmp/bin/podman" "$tmp/bin/uv"
export DISK_MAINT_TEST_UV_LOG="$tmp/uv.log"
export DISK_MAINT_TEST_PODMAN_LOG="$tmp/podman.log"
export DISK_MAINT_TEST_GC_LOG="$tmp/gc.log"
export DISK_MAINT_TEST_NIX_LOG="$tmp/nix.log"
export GHQ_CLEAN_TEST_LOG="$tmp/ghq-clean.log"
export GHQ_CLEAN_SCRIPT="$tmp/ghq-clean-stub"
cat >"$GHQ_CLEAN_SCRIPT" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$GHQ_CLEAN_TEST_LOG"
exit "${GHQ_CLEAN_TEST_STATUS:-0}"
EOF
chmod +x "$GHQ_CLEAN_SCRIPT"
ln -s "$(command -v bun)" "$tmp/bin/bun"
export PATH="$tmp/bin:/usr/bin:/bin"

cat >"$tmp/bin/df" <<'EOF'
#!/bin/sh
[ "$1" = "-Pk" ] && [ "$2" = "$HOME" ] || exit 1
echo 'Filesystem 1024-blocks Used Available Capacity Mounted on'
case "$DISK_FIXTURE" in
  below) echo '/dev/mock 10000 9001 999 91% /' ;;
  on-target) echo '/dev/mock 10000 9000 1000 90% /' ;;
  apfs) echo '/dev/mock 10000 7001 999 88% /' ;;
  missing) exit 1 ;;
  after-gc)
    available=999
    if [ -s "$DISK_MAINT_TEST_GC_LOG" ]; then available=1000; fi
    echo "/dev/mock 10000 8000 $available 90% /"
    ;;
esac
EOF
chmod +x "$tmp/bin/df"
for sample in below apfs; do
  out=$(DISK_FIXTURE=$sample DISK_MAINT_TEST_PODMAN_LOG="$tmp/boundary-podman.log" bash "$script" --dry-run) && fail "空き 9.99% で回収を開始しなかった"
  grep -q 'nix: 30 日超の generation' <<<"$out" || fail "空き 9.99% で nix GC の段に入っていない"
done
out=$(DISK_FIXTURE=on-target bash "$script" --dry-run)
grep -q '空き率が目標以上' <<<"$out" || fail "空き 10% で回収を開始した"
out=$(DISK_FIXTURE=missing bash "$script" 2>&1) && fail "容量の欠測を成功として扱った"
grep -q '空き容量を取得できません' <<<"$out" || fail "容量の欠測を表示しない"
[ -d "$repo/.pnpm-store" ] || fail "容量の欠測時に回収を実行した"
mkdir "$tmp/recovery-home"
out=$(HOME="$tmp/recovery-home" DISK_FIXTURE=after-gc DISK_MAINT_TEST_GC_LOG="$tmp/recovery-gc.log" bash "$script")
grep -q '空き 10%' <<<"$out" || fail "回収後の空き 10% を認識しない"
grep -q 'hardlink 化' <<<"$out" && fail "回収目標に到達後も次の段を実行した"
rm "$tmp/bin/df"

# 空き率が目標以上でも tombstone と size 記録は毎回。ladder は回さない
mkdir -p "$HOME/go/pkg/mod/example" "$HOME/go/src" "$HOME/Library/pnpm/store" "$HOME/.cache/mise"
touch "$HOME/go/pkg/mod/example/dep"
chmod a-w "$HOME/go/pkg/mod/example"
for path in go/src Library/pnpm .config/mise .local/share/mise .local/state/mise; do
  mkdir -p "$HOME/$path"
  echo unique >"$HOME/$path/keep"
  chmod a-w "$HOME/$path/keep"
done
mkdir -p "$repo/"$'line\nbreak/.pnpm-store' "$repo/line"
out=$(TARGET_PCT=0 bash "$script" --dry-run)
[ -e "$HOME/go/pkg/mod/example/dep" ] || fail "dry-run が Go module を消した"
grep -Fq "保留: $repo/.pnpm-store" <<<"$out" || fail "repo の store 候補を表示しない"
grep -Fq "保留: $HOME/ghq/.pnpm-store" <<<"$out" || fail "ghq の store 候補を表示しない"
[ -d "$repo/.pnpm-store" ] || fail "dry-run が .pnpm-store を消した"
[ ! -e "$sizes" ] || fail "dry-run が sizes.tsv に書いた"
grep -q '^==> sizes: ' <<<"$out" || fail "size 記録を表示しない"
out=$(TARGET_PCT=0 bash "$script")
grep -q '空き率が目標以上なので何もしない' <<<"$out" || fail "目標以上で ladder を止めていない"
[ -e "$HOME/.cache/npm/old.tgz" ] || fail "目標以上で古いファイルを削除した"
[ -e "$artex/import/old.tar.zst" ] || fail "目標以上で artex import を削除した"
[ ! -e "$DISK_MAINT_TEST_GC_LOG" ] || fail "目標以上で nix GC が走った"
[ ! -e "$DISK_MAINT_TEST_PODMAN_LOG" ] || fail "目標以上で podman を触った"
[ "$(tail -n 1 "$GHQ_CLEAN_TEST_LOG")" = "--dry-run" ] || fail "clone inventory をdry-runで呼んでいない"
[ -d "$repo/.pnpm-store" ] || fail "repo の同名ディレクトリを削除した"
[ -d "$HOME/ghq/.pnpm-store" ] || fail "ghq の同名ディレクトリを削除した"
[ -d "$repo/line" ] && [ -d "$repo/"$'line\nbreak/.pnpm-store' ] || fail "改行を含むパスを誤って分割した"
for path in go/pkg/mod Library/pnpm/store .cache/mise; do
  [ ! -e "$HOME/$path" ] || fail "旧キャッシュが残った: $path"
done
for path in go/src Library/pnpm .config/mise .local/share/mise .local/state/mise; do
  [ "$(cat "$HOME/$path/keep")" = unique ] && [ ! -w "$HOME/$path/keep" ] || fail "旧パスのデータまたは権限を変更した: $path"
  grep -Fq "保留: $HOME/${path%/src} " <<<"$out" || fail "旧パスを報告しない: $path"
done
mkdir -p "$tmp/other/mod"
rmdir "$HOME/go/pkg"
ln -s "$tmp/other" "$HOME/go/pkg"
TARGET_PCT=0 bash "$script" >/dev/null
[ -d "$tmp/other/mod" ] || fail "symlink を経由して Go cache を消した"
[ -d "$repo/packages/web/.local" ] || fail "packages/*/.local を削除した (repo 側の責務)"
[ "$(wc -l <"$sizes" | tr -d ' ')" -eq 1 ] || fail "sizes.tsv に 1 行記録されていない"
awk -F'\t' -v d="$(date +%F)" 'NF != 6 || $1 != d || $5 != "NA" || $6 != "NA" { exit 1 }' "$sizes" || fail "oMLX 未導入時の 2 列が欠測になっていない"
mkdir -p "$HOME/.omlx/models" "$HOME/.omlx/cache"
echo model >"$HOME/.omlx/models/weights"
echo cache >"$HOME/.omlx/cache/entries"
out=$(TARGET_PCT=0 bash "$script" --dry-run)
grep -Fq "増加: $HOME/.omlx/" <<<"$out" && fail "oMLX の初観測を増加と表示した"
# 同じ週に再実行しても追記しない。前回記録から増えていれば差分を出す
awk -F'\t' -v OFS='\t' '{ print $1, 0, $3, $4 }' "$sizes" >"$sizes.new" && mv "$sizes.new" "$sizes"
out=$(TARGET_PCT=0 bash "$script")
[ "$(wc -l <"$sizes" | tr -d ' ')" -eq 1 ] || fail "7 日以内の再実行で sizes.tsv に追記した"
grep -q "増加: $artex" <<<"$out" || fail "前回比の増加を表示しない"
grep -Fq "増加: $HOME/.omlx/" <<<"$out" && fail "旧 3 項目 TSV に無い oMLX 列を増加と表示した"
grep -q "増加: $HOME/.local/share/containers" <<<"$out" && fail "増えていない項目を増加と表示した"
week_ago=$(bun --no-install -e 'const d=new Date(); d.setDate(d.getDate()-7); console.log(d.toLocaleDateString("sv-SE"))')
awk -F'\t' -v OFS='\t' -v day="$week_ago" '{ $1 = day; print }' "$sizes" >"$sizes.new" && mv "$sizes.new" "$sizes"
TARGET_PCT=0 bash "$script" >/dev/null
[ "$(wc -l <"$sizes" | tr -d ' ')" -eq 2 ] || fail "ちょうど 7 日前の記録の後に追記していない"
awk -F'\t' 'NR == 2 && (NF != 6 || $5 !~ /^[0-9]+$/ || $6 !~ /^[0-9]+$/) { exit 1 }' "$sizes" || fail "新しい履歴に oMLX の 2 列がない"
dd if=/dev/zero of="$HOME/.omlx/cache/new" bs=1024 count=128 2>/dev/null
out=$(TARGET_PCT=0 bash "$script" --dry-run)
grep -Fq "増加: $HOME/.omlx/cache " <<<"$out" || fail "oMLX cache の増加が出ない"
grep -Fq "増加: $HOME/.omlx/models " <<<"$out" && fail "oMLX cache の増加を models にも計上した"

# 乾燥実行は 30 日を超えた日付 folder だけを提示し、current release を削除候補にしない
out=$(TARGET_PCT=0 bash "$script" --dry-run)
grep -Fq '[archive candidate: older than 30d]' <<<"$out" || fail "古い Codex workspace を提示しない"
grep -Fq "$codex_workspaces/2000-01-01" <<<"$out" || fail "古い Codex workspace の path を表示しない"
grep -Fq "$codex_workspaces/2999-01-01" <<<"$out" && fail "新しい Codex workspace を archive 候補にした"
[ -d "$codex_workspaces/2000-01-01" ] || fail "dry-run が Codex workspace を変更した"

# TARGET_PCT=100 は届かない目標なので全段を通る。最後に候補を出して非 0 で終わる
# dry-run は何も消さない
out=$(TARGET_PCT=100 bash "$script" --dry-run) && fail "目標未達で 0 終了した"
uv_args="cache prune --offline --no-config --cache-dir $HOME/.cache/uv"
grep -Fq "[dry-run] uv $uv_args" <<<"$out" || fail "uv の専用 prune を提示しない"
[ ! -e "$DISK_MAINT_TEST_UV_LOG" ] || fail "目標以上または dry-run で uv を実行した"
[ -e "$HOME/.cache/npm/old.tgz" ] || fail "dry-run が古いファイルを削除した"
grep -q "nix: 30 日超の generation" <<<"$out" || fail "nix GC の見出しが無い"
grep -q '\[dry-run\] nix-collect-garbage$' <<<"$out" || fail "dry-run が nix GC を表示していない"
[ -d "$releases/current" ] || fail "current release が dry-run で維持されていない"
grep -Fq "回収候補: $releases/old" <<<"$out" || fail "古い Codex release を dry-run が提示しない"
grep -Fq "回収候補: $releases/current" <<<"$out" && fail "current Codex release が dry-run の削除候補になった"
[ ! -e "$DISK_MAINT_TEST_GC_LOG" ] || fail "dry-run が nix-collect-garbage を実行した"
for dir in import backups deploy-staging; do
  grep -Fq "[archive candidate] $artex/$dir" <<<"$out" || fail "artex $dir の退避候補がない"
done
grep -Fq 'image local-only' <<<"$out" || fail "dangling image 候補がない"
grep -Fq 'container stopped-work' <<<"$out" || fail "停止済み container 候補がない"
grep -Eq 'prune|machine rm' "$DISK_MAINT_TEST_PODMAN_LOG" && fail "dry-run が podman の削除を実行した"
grep -Fq "$repo/packages/web/.local" <<<"$(TARGET_PCT=100 bash "$script" --dry-run 2>&1 >/dev/null)" || fail "packages/*/.local を候補として報告しない"

# 実削除は 30 日より古いファイルだけ
TARGET_PCT=100 bash "$script" >"$tmp/run.log" && fail "目標未達で 0 終了した"
[ "$(cat "$DISK_MAINT_TEST_UV_LOG")" = "$uv_args" ] || fail "uv を既存 cache に対して正しい引数で 1 回だけ実行していない"
[ -e "$HOME/.cache/uv/in-use" ] || fail "uv のキャッシュを汎用 find で削除した"
[ ! -e "$HOME/.cache/npm/old.tgz" ] || fail "古いキャッシュが残っている"
[ "$(cat "$artex/import/old.tar.zst")" = old ] || fail "古い artex import が消えた"
[ -e "$artex/import/fresh.tar.zst" ] || fail "新しい artex import が消えた"
[ -e "$artex/pg/base" ] || fail "artex pg を削除した"
[ -d "$artex/backups/deploy-a" ] || fail "古い artex 世代が消えた"
[ -d "$artex/backups/deploy-b" ] && [ -d "$artex/backups/deploy-c" ] || fail "新しい artex 世代を消した"
[ -d "$artex/deploy-staging/c1" ] || fail "KEEP 以内の deploy-staging を消した"
grep -q 'prune' "$DISK_MAINT_TEST_PODMAN_LOG" && fail "定期処理で podman prune を実行した"
grep -q 'machine rm' "$DISK_MAINT_TEST_PODMAN_LOG" && fail "--podman-machine 無しで machine を削除した"
[ ! -e "$HOME/Library/Caches/pip/old.whl" ] || fail "古い pip キャッシュが残っている"
[ -f "$tmp/redirected-cache/node-gyp/unique" ] || fail "cache のリンク先を削除した"
[ -e "$HOME/.cache/npm/fresh.tgz" ] || fail "新しいキャッシュが消えた"
[ -d "$releases/old" ] || fail "古い Codex release を再取得確認なしで消した"
[ -d "$releases/current" ] || fail "current Codex release が削除された"
[ "$(readlink "$HOME/.codex/packages/standalone/current")" = "releases/current" ] || fail "current symlink が変わった"
[ "$(cat "$tmp/gc.log")" = "gc " ] || fail "generation を残す GC が 1 回だけ走っていない"
grep -qx 'store optimise' "$tmp/nix.log" || fail "nix store optimise が実行されていない"
grep -q -- '-> caches:' "$tmp/run.log" || fail "段ごとの回収量が出ていない"
TARGET_PCT=100 bash "$script" --days 1 >"$tmp/short.log" 2>&1 && fail "目標未達で 0 終了した"
grep -Fq -- '--podman-machine old' "$tmp/short.log" || fail "停止済み VM を候補に表示しない"
grep -Eq -- '--podman-machine (live|unknown|old\*)' "$tmp/short.log" && fail "VM の候補が不正"
grep -q '^machine rm' "$DISK_MAINT_TEST_PODMAN_LOG" && fail "--days で VM を削除した"
TARGET_PCT=100 bash "$script" --podman-machine old >"$tmp/explicit.log" 2>&1 && fail "目標未達で 0 終了した"
[ "$(grep '^machine rm' "$DISK_MAINT_TEST_PODMAN_LOG")" = 'machine rm --force old' ] || fail "明示した VM だけを削除していない"

bash "$script" --podman-prune --dry-run >/dev/null
if bash "$script" --podman-machine --all >/dev/null 2>&1; then fail "VM 名で option を受け付けた"; fi
if bash "$script" --podman-prune --empty-trash >/dev/null 2>&1; then fail "複数の手動処理を受け付けた"; fi
grep -q 'prune' "$DISK_MAINT_TEST_PODMAN_LOG" && fail "明示指定の dry-run が prune を実行した"
bash "$script" --podman-prune
[ "$(grep prune "$DISK_MAINT_TEST_PODMAN_LOG")" = 'system prune' ] || fail "対話 prune が明示指定時だけ実行されなかった"

# nix が無い環境では nix の段を飛ばす (PATH 依存で store を触らない)
rm -f "$tmp/gc.log" "$tmp/nix.log"
mkdir -p "$tmp/no-nix"
ln -s "$(command -v bun)" "$tmp/no-nix/bun"
out=$(PATH="$tmp/no-nix:/usr/bin:/bin" TARGET_PCT=100 bash "$script") && fail "目標未達で 0 終了した"
grep -q 'nix: ' <<<"$out" && fail "nix 不在時に nix の段を実行した"
[ ! -e "$tmp/gc.log" ] || fail "nix 不在時に nix-collect-garbage を呼んだ"

# --days は整数のみ
if bash "$script" --days abc >/dev/null 2>&1; then
  fail "--days abc が受理された"
fi

# --archive の dry-run は S3 に触れず、source を残す
out=$(ARCHIVE_BUCKET=test-archive TARGET_PCT=100 bash "$script" --dry-run --archive "$codex_workspaces/2000-01-01")
grep -Fq "[dry-run] $codex_workspaces/2000-01-01" <<<"$out" || fail "archive dry-run が候補を表示しない"
[ -d "$codex_workspaces/2000-01-01" ] || fail "archive dry-run が source を削除した"

awk '$0 != "--dry-run" { exit 1 }' "$GHQ_CLEAN_TEST_LOG" || fail "disk maintenance がclone inventoryにapplyを渡した"
out=$(GHQ_CLEAN_TEST_STATUS=1 TARGET_PCT=0 bash "$script" 2>&1)
grep -q 'ghq clone report failed' <<<"$out" || fail "clone report failure がmaintenanceを止めたことを報告しない"

echo "OK: disk-maintenance"
bun --no-install "$root/tests/resource-audit.ts"
