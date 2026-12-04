#!/usr/bin/env bash
# Emergency rollback: pushing any new commit to the ms-a2-rollback branch
# switches ms-a2 to the previous system generation within about a minute.
# No build runs; the previous generation is already in the store.
set -euo pipefail
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
repo=https://github.com/HikaruEgashira/dotfiles.git
profile=/nix/var/nix/profiles/system
state=/var/lib/ms-a2-pull-cd

want=$(git ls-remote "$repo" refs/heads/ms-a2-rollback | cut -f1)
[[ -n $want ]] || exit 0
if [[ ! -f rollback-seen ]]; then
  # First observation only records the trigger; an existing branch is not a request.
  echo "$want" >rollback-seen
  exit 0
fi
[[ $(cat rollback-seen) != "$want" ]] || exit 0

echo "Rollback requested by $want"
systemctl stop ms-a2-pull-cd.service ms-a2-pull-cd.timer
nv=/run/current-system/sw/bin/nixos-version
rev=$($nv --configuration-revision || true)
[[ -n $rev ]] && echo "$rev" >"$state/rejected"
if [[ -L $state/previous ]]; then
  # An interrupted trial left the boot profile on the old generation: restore it.
  target=$(readlink -e "$state/previous")
  nix-env --profile "$profile" --set "$target"
  rm "$state/previous"
else
  nix-env --profile "$profile" --rollback
fi
"$(readlink -f "$profile")/bin/switch-to-configuration" switch
echo "$want" >rollback-seen
systemctl start ms-a2-pull-cd.timer
echo "Rolled back from $rev to $($nv --configuration-revision)"
