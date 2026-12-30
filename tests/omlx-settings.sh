#!/usr/bin/env bash
set -eu
exec bun test "$(dirname "$0")/omlx-settings.test.ts"
