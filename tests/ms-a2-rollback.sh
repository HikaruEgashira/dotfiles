#!/usr/bin/env bash
# hosts/ms-a2/rollback.sh が、ms-a2-rollback への push だけに反応して、拒否していない直前の世代へ戻すことを検証する
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
export FAKE=$work PATH="$work/bin:$PATH"
sed "s|/run/current-system|$work/current|g; s|/nix/var/nix/profiles/system|$work/profile|g; s|/var/lib/ms-a2-pull-cd|$work/cd|g" \
  "$root/hosts/ms-a2/rollback.sh" >"$work/rollback.sh"

cat >"$work/bin/ms-a2-source" <<'SH'
#!/usr/bin/env bash
case "$*" in
  name) echo ms-a2 ;;
  "head ms-a2-rollback") [[ ! -e $FAKE/offline ]] && cat "$FAKE/branch" ;;
  *) exit 2 ;;
esac
SH
# 本物と同じく、--set は最大の番号の次に作り、最大の番号の世代と同じ中身ならそれを使う
cat >"$work/bin/nix-env" <<'SH'
#!/usr/bin/env bash
[[ $3 == --set ]] || exit 2
last=0
while [[ -L $2-$((last + 1))-link ]]; do last=$((last + 1)); done
if ((last == 0)) || [[ $(readlink "$2-$last-link") != "$4" ]]; then
  last=$((last + 1))
  ln -s "$4" "$2-$last-link"
fi
ln -sfn "$(basename "$2")-$last-link" "$2"
SH
cat >"$work/bin/systemctl" <<'SH'
#!/usr/bin/env bash
[[ $* == "stop ms-a2-pull-cd.service" ]]
SH
cat >"$work/bin/systemd-run" <<'SH'
#!/usr/bin/env bash
[[ ${*: -1} == switch ]] || exit 2
to=${*: -2:1}
ln -sfn "${to%/bin/switch-to-configuration}" "$FAKE/current"
echo switched >>"$FAKE/switched"
SH
chmod +x "$work"/bin/*

# 引数の commit を順に適用した状態にする
apply() {
  local rev
  for rev in "$@"; do
    mkdir -p "$work/$rev/sw/bin"
    printf '#!/usr/bin/env bash\necho %s\n' "$rev" >"$work/$rev/sw/bin/nixos-version"
    chmod +x "$work/$rev/sw/bin/nixos-version"
    nix-env --profile "$work/profile" --set "$work/$rev"
    ln -sfn "$work/$rev" "$work/current"
  done
}
reset() {
  rm -rf "$work/state" "$work/cd" "$work/switched" "$work/offline" "$work"/profile*
  mkdir "$work/state" "$work/cd"
  : >"$work/branch"
  apply "$@"
}
run() { (cd "$work/state" && bash "$work/rollback.sh") >"$work/out" 2>&1; }
fail() {
  echo "FAIL: $1" >&2
  cat "$work/out" >&2
  exit 1
}
on() { [[ $(readlink "$work/current") == "$work/$1" && $(readlink -f "$work/profile") == "$work/$1" ]]; }
rejects() { [[ $(cat "$work/cd/rejected") == "$1" ]] && grep -qxF "$1" "$work/cd/rejected-all"; }
untouched() { [[ ! -e $work/switched && ! -e $work/cd/rejected && ! -e $work/cd/rejected-all ]] && on "$1"; }
request() {
  echo "$1" >"$work/branch"
  run
}

reset c1 c2
echo dotfiles-branch >"$work/state/rollback-seen"
echo existing >"$work/branch"
run || fail "the first observation must succeed"
untouched c2 || fail "an existing branch must not roll back, whatever the former repository's branch was"
run || fail "an unchanged branch must not roll back"
untouched c2 || fail "an unchanged branch must not roll back"
request pushed || fail "a push must roll back and reject the revision"
{ on c1 && rejects c2; } || fail "a push must roll back and reject the revision"
rm "$work/switched"
run || fail "a handled request must succeed"
[[ ! -e $work/switched ]] || fail "one push must roll back once"

reset c1 c2
run || fail "a missing branch must not roll back"
untouched c2 || fail "a missing branch must not roll back"
request created || fail "creating the branch later is a request"
{ on c1 && rejects c2; } || fail "creating the branch later is a request"

reset c1 c2
run || fail "a missing branch must succeed"
touch "$work/offline"
! run || fail "an unreachable repository must fail the run"
untouched c2 || fail "an unreachable repository must not roll back"

# 直した c3 も悪かったとき、番号が 1 つ前の c2 ではなく c1 に戻り、c2 と c3 の両方を拒否したままにする
reset c0 c1 c2
run || fail "a missing branch must succeed"
request first || fail "the first rollback must succeed"
apply c3
request second || fail "a rollback after a rollback must succeed"
on c1 || fail "a rejected generation must be skipped"
rejects c3 || fail "the second revision must be rejected too"
grep -qxF c2 "$work/cd/rejected-all" || fail "the first rejection must be kept"
request third || fail "one more request must go one good generation further back"
on c0 || fail "one more request must go one good generation further back"
for rev in c1 c2 c3; do
  grep -qxF "$rev" "$work/cd/rejected-all" || fail "$rev must stay rejected"
done
! request fourth || fail "a request without an earlier generation must fail"
on c0 || fail "a request without an earlier generation must change nothing"
run || fail "a request without an earlier generation must not repeat"

# dotfiles の世代が残した rejected は 1 行だけで、その世代は profile に残っている
reset c1 c2
apply c1
echo c2 >"$work/cd/rejected"
apply c3
run || fail "a missing branch must succeed"
request pushed || fail "a former rejection must be honored"
on c1 || fail "a former rejection must be honored"
grep -qxF c2 "$work/cd/rejected-all" || fail "a former rejection must be kept"

# 試行の途中。profile はまだ前の世代を指す
reset c0 c1
run || fail "a missing branch must succeed"
ln -s "$work/c1" "$work/cd/previous"
printf 'c2\n1\n' >"$work/cd/trial"
request during-trial || fail "an interrupted trial must return to the generation before it"
{ on c1 && rejects c2; } || fail "an interrupted trial must return to the generation before it"
[[ ! -L $work/cd/previous && ! -e $work/cd/trial ]] || fail "the trial markers must be removed"
! grep -qxF c1 "$work/cd/rejected-all" || fail "only the trial must be rejected"

# 障害で保留になった commit を、戻った先の世代が適用し直してはならない
reset c0 c1
run || fail "a missing branch must succeed"
printf 'c2\n1\n' >"$work/cd/trial"
request pushed || fail "a request must reject a waiting trial"
{ on c0 && rejects c1 && grep -qxF c2 "$work/cd/rejected-all"; } || fail "a request must reject a waiting trial"

echo "ok: ms-a2 rollback"
