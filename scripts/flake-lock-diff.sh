#!/usr/bin/env bash
# HEAD の flake.lock と作業ツリーの flake.lock を比べ、変わった input の旧 rev と新 rev を標準出力と job summary に書く
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

git show HEAD:./flake.lock >"$tmp/old.json"

# node 名は番号が振り直されるので、root からの経路を input の名前にする。配列の input は follows で実体を持たない
# shellcheck disable=SC2016
jq -rn --slurpfile old "$tmp/old.json" --slurpfile new flake.lock '
  def walk_inputs($nodes; $node; $prefix):
    ($nodes[$node].inputs // {}) | to_entries[] | select(.value | type == "string")
    | "\($prefix)\(.key)" as $path
    | {key: $path, value: ($nodes[.value].locked // {})},
      walk_inputs($nodes; .value; "\($path)/");
  def locked_inputs: . as $lock | [walk_inputs($lock.nodes; $lock.root; "")] | from_entries;
  def rev($absent): if . == null then $absent elif .rev then "`\(.rev)`" else "(rev なし)" end;
  ($old[0] | locked_inputs) as $o | ($new[0] | locked_inputs) as $n
  | [($o + $n) | keys[] | select($o[.] != $n[.])
     | "| \(.) | \($o[.] | rev("(なし)")) | \($n[.] | rev("(削除)")) |"] as $rows
  | "### flake.lock の変更", "",
    if $rows == [] then "変更なし"
    else "| input | 旧 rev | 新 rev |", "| --- | --- | --- |", $rows[] end
' >"$tmp/report.md"

tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}" <"$tmp/report.md"
