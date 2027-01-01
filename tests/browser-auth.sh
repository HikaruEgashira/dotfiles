#!/usr/bin/env bash
# approver の署名とアクセス判定、および vault をシンクライアントだけに置く構成 (threat-model F13) を確かめる
set -euo pipefail
cd "$(dirname "$0")/.."
nix eval --raw '.#checks.x86_64-linux.browser-auth-tiers.name' >/dev/null
bun --no-install tests/browser-auth-approver.ts
