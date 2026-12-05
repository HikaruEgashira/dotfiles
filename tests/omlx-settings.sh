#!/usr/bin/env bash
set -eu
exec python3 -I -B "$(dirname "$0")/omlx-settings.py"
