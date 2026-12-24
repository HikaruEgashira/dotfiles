#!/usr/bin/env bash
# sandbox の gh wrapper が token を発行・差し替えせず、残量が少ないときだけ担当の枠で止めることを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
mkdir -p "$tmp/bin"
touch "$tmp/budget.ts"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

cat >"$tmp/bin/gh" <<'MOCK'
#!/usr/bin/env bash
if [ "$*" = "api rate_limit --jq [.resources.core.remaining, .resources.graphql.remaining] | min" ]; then
  printf '%s\n' "$LEFT"
  exit 0
fi
printf '%s\n' "${GH_TOKEN-unset}" >"$MOCK_DIR/token"
printf '%s\n' "$*" >"$MOCK_DIR/args"
MOCK
cat >"$tmp/bin/bun" <<'MOCK'
#!/usr/bin/env bash
[ "$*" = "$MOCK_DIR/budget.ts gate agent-1" ] || exit 64
[ -z "$WAIT" ] && exit 0
printf '%s\n' "$WAIT"
exit 1
MOCK
chmod +x "$tmp/bin/gh" "$tmp/bin/bun"

nix eval --raw '.#homeConfigurations."hikae@mac-studio".config.home.file.".config/ai-sandbox/bin/gh".source.text' >"$tmp/raw"
if grep -Eq 'local-token|HIKAEVI_|export GH_TOKEN' "$tmp/raw"; then
  fail 'the wrapper mints or replaces a token'
fi
sed -E -e "s|^real=.*|real=$tmp/bin/gh|" -e "s|^budget=.*|budget=$tmp/budget.ts|" "$tmp/raw" >"$tmp/wrapper"
for line in "real=$tmp/bin/gh" "budget=$tmp/budget.ts"; do
  grep -Fxq "$line" "$tmp/wrapper" || fail "could not replace ${line%%=*}"
done

# run <期待する exit code> <gate の待ち秒数、空なら枠内> <API の残量> [GH_TOKEN]
run() {
  local want=$1 code=0
  rm -f "$tmp/token" "$tmp/args"
  env -u GH_TOKEN -u LEDGER_AGENT PATH="$tmp/bin:$PATH" MOCK_DIR="$tmp" WAIT="$2" LEFT="$3" \
    CLAUDE_CODE_SESSION_ID=agent-1 ${4:+GH_TOKEN="$4"} bash "$tmp/wrapper" pr list -R o/r 2>"$tmp/stderr" || code=$?
  [ "$code" = "$want" ] || fail "exit $code, want $want ($2/$3): $(cat "$tmp/stderr")"
}

run 0 "" 5000
[ "$(cat "$tmp/token") $(cat "$tmp/args")" = "unset pr list -R o/r" ] || fail 'the call was changed'
run 0 9999 5000 explicit
[ "$(cat "$tmp/token")" = explicit ] || fail 'an explicit GH_TOKEN was replaced'
run 0 9999 1000
[ -f "$tmp/args" ] || fail 'a call above the reserve was stopped'
run 75 9999 999
[ ! -f "$tmp/args" ] || fail 'a call below the reserve went through'

echo 'ok: the gh wrapper keeps the caller auth and applies only the budget gate'
