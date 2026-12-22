#!/usr/bin/env bash
# Emergency rollback: pushing any new commit to the ms-a2-rollback branch
# switches ms-a2 to the previous system generation on the next poll (about every 15 seconds).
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
# Only the in-flight trial stops; the timer keeps running and the rejected
# marker below keeps it from re-applying the rolled-back revision.
systemctl stop ms-a2-pull-cd.service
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
echo "$want" >rollback-seen
# The older generation may not define this unit, and switching stops units it
# lacks. Run the switch in its own transient unit so it is not killed midway.
systemd-run --unit="ms-a2-rollback-switch-$(date +%s)" --collect --no-block \
  "$(readlink -f "$profile")/bin/switch-to-configuration" switch
echo "Rolling back from $rev"
