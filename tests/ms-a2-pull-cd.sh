#!/usr/bin/env bash
# hosts/ms-a2/pull-cd.sh の適用・延期・復元を、git と nix と systemd を差し替えて検証する
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
export FAKE=$work PATH="$work/bin:$PATH"
sed "s|/run/current-system|$work/current|g; s|/nix/var/nix/profiles/system|$work/profile|g" \
  "$root/hosts/ms-a2/pull-cd.sh" >"$work/pull-cd.sh"

cat >"$work/bin/git" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "init "*) mkdir -p source/.git ;;
  *rev-parse*) echo new ;;
esac
SH
cat >"$work/bin/nix" <<'SH'
#!/usr/bin/env bash
ln -sfn "$FAKE/new" candidate
echo "$FAKE/new"
SH
cat >"$work/bin/nix-env" <<'SH'
#!/usr/bin/env bash
ln -sfn "$4" "$2"
SH
cat >"$work/bin/systemctl" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *gh-job-*) cat "$FAKE/jobs" ;;
  list-units*) printf '%s loaded active running x\n' kept.service retired.service ;;
  is-active*) [[ "${*: -1}" != "$(cat "$FAKE/down")" ]] ;;
esac
SH
chmod +x "$work"/bin/*

generation() {
  local dir=$work/$1 unit
  mkdir -p "$dir/bin" "$dir/sw/bin" "$dir/etc/systemd/system"
  printf '#!/usr/bin/env bash\necho %s\n' "$1" >"$dir/sw/bin/nixos-version"
  cat >"$dir/bin/switch-to-configuration" <<SH
#!/usr/bin/env bash
case "\$1" in test | switch) ln -sfn "$dir" "$work/current" ;; esac
SH
  chmod +x "$dir/sw/bin/nixos-version" "$dir/bin/switch-to-configuration"
  for unit in "${@:2}"; do touch "$dir/etc/systemd/system/$unit"; done
}
# 引数は新しい世代が宣言するサービス
reset() {
  rm -rf "$work/old" "$work/new" "$work/state"
  mkdir "$work/state"
  generation old kept.service retired.service
  generation new "$@"
  ln -sfn "$work/old" "$work/current"
  ln -sfn "$work/old" "$work/profile"
  : >"$work/jobs"
  : >"$work/down"
}
run() { (cd "$work/state" && bash "$work/pull-cd.sh") >"$work/out" 2>&1; }
fail() {
  echo "FAIL: $1" >&2
  cat "$work/out" >&2
  exit 1
}
on() { [[ $(readlink "$work/current") == "$work/$1" && $(readlink "$work/profile") == "$work/$1" ]]; }

reset kept.service
run || fail "a removed service must not block the switch"
on new || fail "removal: new generation is not applied"
[[ $(cat "$work/state/applied") == new ]] || fail "removal: revision is not recorded"
[[ $(grep -c '^<4>' "$work/out") == 1 ]] || fail "removal: only the removed service must be named"
grep -q '^<4>Stopping retired.service: new ' "$work/out" || fail "removal: only the removed service must be named"

reset kept.service retired.service
run || fail "an unchanged service set must apply"
on new || fail "unchanged: new generation is not applied"
! grep -q '^<4>' "$work/out" || fail "unchanged: nothing stops, so nothing may be named"

reset kept.service
echo gh-runner-dispatcher.service >"$work/down"
! run || fail "a failed health check must fail the run"
on old || fail "health check: previous generation is not restored"
[[ $(cat "$work/state/rejected") == new && ! -e $work/state/applied && ! -L $work/state/previous ]] ||
  fail "health check: revision must be rejected"

reset kept.service
echo gh-job-1.service >"$work/jobs"
run || fail "waiting for jobs must succeed"
on old || fail "jobs: a fresh revision must wait"
[[ ! -e $work/state/applied ]] || fail "jobs: a fresh revision must wait"

echo "ok: ms-a2 pull-cd"
