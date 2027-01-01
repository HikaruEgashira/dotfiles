#!/usr/bin/env bash
# mac-studio の観測が、3 回連続の異常で alert、2 回連続の正常で recovered になることと、script が store から動くことを確かめる
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
filter="$root/hosts/mac-studio/agents/tail-monitor.jq"
last='{}'

# step <epoch> <T3 の状態> <期待する event>
step() {
  last=$(jq -ce --arg ts ok --arg http "$2" --arg peer ok --arg sleep ok --arg sleepcfg ok --arg air ok \
    --argjson now "$1" -f "$filter" <<<"$last")
  local got
  got=$(jq -r .checks.t3.event <<<"$last")
  [ "$got" = "$3" ] || {
    printf 'FAIL: at %s (%s) event is %s, want %s\n' "$1" "$2" "$got" "$3" >&2
    exit 1
  }
}
step 1000 ok healthy
step 1060 unreachable miss
step 1120 unreachable miss
step 1180 unreachable alert
step 1240 ok recovering
step 1300 ok recovered
step 1360 unknown unobserved
step 1420 unreachable miss
step 1480 unreachable miss
# 180 秒を超える空白は連続とみなさない
step 2000 unreachable miss

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# 一覧の query は本物の jq で評価し、削除は記録だけする
cat >"$tmp/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
"api rate_limit"*) echo "${BUDGET:-true}" ;;
*"-X DELETE"*) echo "${@: -1}" >>"$TMP_DIR/deleted" ;;
*) jq -r "${@: -1}" "$TMP_DIR/artifacts.json" ;;
esac
STUB
chmod +x "$tmp/gh"
jq -n '
  def item($id; $name; $age): {id: $id, name: $name, expired: false, created_at: (now - $age | todate)};
  {artifacts: ([
    item(1; "intake-source-1"; 7200), item(2; "activation"; 7200), item(3; "intake-source-2"; 600),
    (item(4; "info"; 7200) | .expired = true)
  ] + ([
    "lambda-arm64", "claude-quota", "x-claude-quota", "usage", "x-usage", "agent", "x-agent", "repair-transcript-1",
    "securefix-0a", "doctor-state-1", "actions-duration-observations", "convergence-snapshot"
  ] | to_entries | map(item(.key + 10; .value; 7200))))}' >"$tmp/artifacts.json"
purge() { TMP_DIR=$tmp PURGE_GH=$tmp/gh PURGE_PACE=0 bash "$root/hosts/mac-studio/agents/artifact-purge.sh"; }
BUDGET=false purge | grep -q 'deleted=0 failed=0 deferred=1'
[ ! -e "$tmp/deleted" ]
purge | grep -q 'deleted=2 failed=0 deferred=0'
[ "$(sed 's|.*/||' "$tmp/deleted" | xargs)" = '1 2' ] || {
  echo "FAIL: purge deleted $(xargs <"$tmp/deleted")" >&2
  exit 1
}

test -x "$root/hosts/mac-studio/index-01/pair.swift"
nix eval --json "$root#homeConfigurations" --apply '
  homes:
  let
    studio = homes."hikae@mac-studio".config;
    air = homes.hikae.config;
    agents = studio.launchd.agents;
    scripts = [ "studio-t3-login" "studio-tail-monitor" "artifact-purge" ];
    exclusive = name:
      (builtins.getAttr name agents).enable && !(builtins.hasAttr name air.launchd.agents);
  in
  assert builtins.all exclusive (scripts ++ [ "omlx" "versailles-index" ]);
  assert studio.home.activation ? omlxLimits && !(air.home.activation ? omlxLimits);
  assert studio.home.activation ? versaillesIndexServe && !(air.home.activation ? versaillesIndexServe);
  assert builtins.elem "setupLaunchAgents" studio.home.activation.versaillesIndexServe.after;
  assert studio.dotfiles.browserAuth.bridge.enable && !air.dotfiles.browserAuth.bridge.enable;
  assert !(agents ? claude-otel-collector) && !(agents ? claude-otel-refresh);
  assert air.launchd.agents ? claude-otel-collector && air.launchd.agents ? claude-otel-refresh;
  {
    programs = map (name: (builtins.getAttr name agents).config.ProgramArguments) scripts;
    omlx = agents.omlx.config.ProgramArguments;
    receiver = agents.versailles-index.config;
    serve = studio.home.activation.versaillesIndexServe.data;
  }
' >"$tmp/studio.json"
jq -e '
  all(.programs[]; last | startswith("/nix/store/")) and
  .omlx[-5:] == ["--host", "127.0.0.1", "--port", "18372", "--headless"] and
  (.receiver |
    .Label == "dev.egahika.versailles-index" and .Umask == 63 and .KeepAlive and .RunAtLoad and
    (.ProgramArguments | length == 5 and (.[0] | test("^/nix/store/.+/bin/python3$")) and
      .[1:3] == ["-I", "-B"] and (.[3] | test("^/nix/store/.+-versailles-index[.]py$")) and
      (.[4] | test("^/nix/store/.+/bin/ffmpeg$"))))
' "$tmp/studio.json" >/dev/null

# DNS や証明書を確認できなかったとき、次の適用で経路を再設定しない。
jq -r .serve "$tmp/studio.json" >"$tmp/activate"
(
  export HOME="$tmp/home"
  unset DRY_RUN_CMD
  marker="$HOME/.local/state/versailles-index/serve-configured"
  umask 077
  mkdir -p "${marker%/*}"
  # shellcheck disable=SC2329 # Home Manager calls run from the sourced activation.
  run() {
    case "$1" in
    /bin/mkdir)
      [[ $4 == "$marker" || $4 == "$marker/verified" ]] || exit 1
      mkdir -m 700 "$4"
      ;;
    */bin/python3)
      [[ $2 == -IB && $3 == /nix/store/*-serve.py ]] || exit 1
      echo "$4" >>"$tmp/actions"
      [ "$4" != "${refuse:-}" ]
      ;;
    *) exit 1 ;;
    esac
  }
  activate_test() {
    # shellcheck disable=SC1091
    source "$tmp/activate"
  }
  DRY_RUN_CMD="echo" activate_test
  [ ! -e "$tmp/actions" ]
  refuse=add activate_test
  [ ! -e "$marker" ]
  refuse=verify activate_test
  [ -d "$marker" ]
  [ ! -e "$marker/verified" ]
  activate_test
  [ -d "$marker/verified" ]
  activate_test
  [ "$(xargs <"$tmp/actions")" = "add add verify verify" ]
)
nix shell --inputs-from "$root" nixpkgs#python3 nixpkgs#ffmpeg --command python3 -IB "$root/tests/mac-studio-index-01.py" --live-sockets
python3 -IB "$root/tests/mac-studio-index-01-serve.py"
echo 'ok: studio agents run from the store and classify observations'
