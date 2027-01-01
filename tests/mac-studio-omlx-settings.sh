#!/usr/bin/env bash
set -eu
exec bun test "$(dirname "$0")/mac-studio-omlx-settings.test.ts"
