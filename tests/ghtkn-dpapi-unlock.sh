#!/usr/bin/env bash
# DPAPI と ghtkn を stub にし、解除 helper の成否と、passphrase をどこにも残さないことを固定する
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
helper="$root/modules/programs/ghtkn/dpapi-unlock.py"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
secret='correct horse battery'
store="$tmp/state/passphrase.dpapi"
trace="$tmp/trace"
mode="$tmp/mode"
received="$tmp/received"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

# 暗号化の代わりに byte を反転し、argv と環境変数を記録する
cat >"$tmp/powershell" <<'PY'
#!/usr/bin/env python3
import base64, os, sys
root = os.path.dirname(os.path.abspath(__file__))
with open(root + "/trace", "a") as f:
    print("powershell", sys.argv[1:], dict(os.environ), file=f)
data = base64.b64decode(sys.stdin.read())
if open(root + "/mode").read().strip() == "dpapi-fail":
    print("correct horse battery")
    print("correct horse battery", file=sys.stderr)
    sys.exit(1)
sys.stdout.write(base64.b64encode(bytes(b ^ 0xFF for b in data)).decode())
PY

cat >"$tmp/ghtkn" <<'PY'
#!/usr/bin/env python3
import getpass, os, sys
root = os.path.dirname(os.path.abspath(__file__))
with open(root + "/trace", "a") as f:
    print("ghtkn", sys.argv[1:], dict(os.environ), file=f)
if not sys.stdin.isatty():
    sys.exit("a terminal is required")
mode = open(root + "/mode").read().strip()
if mode == "unlocked":
    sys.exit(0)
if mode == "no-key":
    getpass.getpass("Enter a new agent passphrase: ", sys.stderr)
    sys.exit(0)
sys.stderr.write("Enter the agent passphrase: ")
sys.stderr.flush()
line = sys.stdin.readline().rstrip("\n")
if mode == "refresh":
    sys.stderr.write("Continue? (y/N): ")
    sys.stderr.flush()
    answer = sys.stdin.readline()
    open(root + "/answered", "w").write(answer)
    sys.exit(0)
if line != "correct horse battery":
    sys.exit("incorrect passphrase")
open(root + "/received", "w").write("ok")
PY
chmod +x "$tmp/powershell" "$tmp/ghtkn"

run() {
  python3 -I "$helper" --ghtkn "$tmp/ghtkn" --powershell "$tmp/powershell" --store "$store" --timeout 10 "$@"
}

# 端末での登録を再現する。引数は 2 回分の入力
cat >"$tmp/register.py" <<'PY'
import os, pty, sys
first, second, cmd = sys.argv[1], sys.argv[2], sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out = b""
answers = [(b"passphrase: ", first), (b"Confirm: ", second)]
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    if answers and answers[0][0] in out:
        os.write(fd, answers.pop(0)[1].encode() + b"\n")
sys.stdout.buffer.write(out)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
register() {
  python3 -I "$tmp/register.py" "$1" "$2" python3 -I "$helper" --ghtkn "$tmp/ghtkn" --powershell "$tmp/powershell" --store "$store" --timeout 10 register
}

expect_fail() {
  local name=$1 reason=$2
  shift 2
  if "$@" >"$tmp/out" 2>&1; then fail "$name exited 0"; fi
  grep -Fq "$reason" "$tmp/out" || {
    cat "$tmp/out" >&2
    fail "$name did not report: $reason"
  }
  if grep -Fq "$secret" "$tmp/out"; then fail "$name printed the passphrase"; fi
}

echo ok >"$mode"
: >"$trace"

expect_fail 'missing store' 'no stored passphrase' run unlock
[ ! -s "$trace" ] || fail 'missing store still ran a child process'
expect_fail 'register without a terminal' 'needs a terminal' run register </dev/null
expect_fail 'mismatched register' 'do not match' register "$secret" other
[ ! -e "$store" ] || fail 'failed register left a stored value'

register "$secret" "$secret" >"$tmp/out" 2>&1 || {
  cat "$tmp/out" >&2
  fail 'register failed'
}
if grep -Fq "$secret" "$tmp/out"; then fail 'register echoed the passphrase'; fi
[ "$(stat -c %a "$store" 2>/dev/null || stat -f %Lp "$store")" = 600 ] || fail 'stored value is not 0600'

run unlock >"$tmp/out" 2>&1 || {
  cat "$tmp/out" >&2
  fail 'unlock failed'
}
[ -e "$received" ] || fail 'the agent did not receive the passphrase'
if grep -Fq "$secret" "$tmp/out"; then fail 'unlock printed the passphrase'; fi
if grep -Fq -- '--enable-refresh' "$trace"; then fail 'unlock enabled refresh tokens on WSL'; fi

echo unlocked >"$mode"
run unlock >/dev/null || fail 'unlock is not idempotent'

echo dpapi-fail >"$mode"
rm -f "$received"
expect_fail 'decrypt failure' 'DPAPI Unprotect failed' run unlock
[ ! -e "$received" ] || fail 'decrypt failure still reached the agent'

echo no-key >"$mode"
expect_fail 'uninitialized agent' 'no key yet' run unlock
echo refresh >"$mode"
expect_fail 'refresh token removal' 'need confirmation' run unlock
[ ! -e "$tmp/answered" ] || fail 'the refresh token confirmation was answered'

echo ok >"$mode"
register wrong wrong >/dev/null 2>&1
expect_fail 'wrong passphrase' 'ghtkn agent unlock failed' run unlock
printf 'not base64!\n' >"$store"
expect_fail 'corrupt store' 'unreadable' run unlock

# argv・環境変数・保管 dir に、平文も base64 も残らない
encoded=$(printf %s "$secret" | base64)
if grep -Fq -e "$secret" -e "$encoded" "$trace"; then fail 'the passphrase reached argv or the environment'; fi
register "$secret" "$secret" >/dev/null 2>&1
if grep -rFq -e "$secret" -e "$encoded" "$tmp/state"; then fail 'the passphrase was stored in plain text'; fi
[ "$(find "$tmp/state" -type f | wc -l)" -eq 1 ] || fail 'temporary files were left in the store'

printf '%s\n' 'ok: ghtkn-unlock unlocks from the DPAPI store and fails without leaking the passphrase'
