#!/usr/bin/env bash
set -eu
base=$(git rev-parse --show-toplevel)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cd "$temp"
git init -q
git remote add origin https://github.com/gh-intel/sample.git
dispatch="$base/scripts/sca-npm-dispatch.sh"
bash "$dispatch" npm /usr/bin/false /usr/bin/true ci
if bash "$dispatch" npm /usr/bin/true /usr/bin/true install arbitrary; then exit 1; fi
if bash "$dispatch" npx /usr/bin/true /usr/bin/true arbitrary; then exit 1; fi
bash "$dispatch" npm /usr/bin/true /usr/bin/false run build
git remote set-url origin https://github.com/other/example.git
bash "$dispatch" npm /usr/bin/true /usr/bin/false install arbitrary
