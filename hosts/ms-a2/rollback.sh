#!/usr/bin/env bash
# Emergency rollback: pushing any new commit to the ms-a2-rollback branch
# switches ms-a2 to the previous system generation on the next poll (about every 15 seconds).
# No build runs; the previous generation is already in the store.
set -euo pipefail
profile=/nix/var/nix/profiles/system
state=/var/lib/ms-a2-pull-cd

# Named after the watched repository: when repo changes, the branch of the former one is no request here.
seen=seen-$(ms-a2-source name)

want=$(ms-a2-source head ms-a2-rollback)
if [[ ! -f $seen ]]; then
  # The first observation only records the branch (or its absence); an existing branch is not a request.
  echo "${want:-none}" >"$seen"
  exit 0
fi
[[ -n $want && $(cat "$seen") != "$want" ]] || exit 0

echo "Rollback requested by $want"
# Only the in-flight trial stops; the timer keeps running and the rejected
# markers below keep it from re-applying the rolled-back revision.
systemctl stop ms-a2-pull-cd.service

revision() { "$1/sw/bin/nixos-version" --configuration-revision 2>/dev/null || true; }
# The two files are described in pull-cd.sh.
reject() {
  [[ -n $1 ]] || return 0
  cat "$state/rejected" >>"$state/rejected-all" 2>/dev/null || true
  echo "$1" | tee -a "$state/rejected-all" >"$state/rejected"
}

rev=$(revision /run/current-system)
trial=
if [[ -f $state/trial ]]; then trial=$(head -n1 "$state/trial"); fi
target=
if [[ -L $state/previous ]]; then
  # An interrupted trial left the boot profile on the old generation: restore it. Only the trial was bad.
  target=$(readlink -e "$state/previous")
  reject "${trial:-$rev}"
else
  # A revision that waits for another trial would be applied again by the older generation.
  reject "$trial"
  reject "$rev"
  # Not `nix-env --rollback`: it goes to the next lower number, and after an earlier rollback that is the
  # generation which was rejected then.
  current=$(readlink -e "$profile")
  number=$(readlink "$profile")
  number=${number%-link}
  number=${number##*-}
  while ((--number > 0)); do
    link=$profile-$number-link
    [[ -e $link && $(readlink -e "$link") != "$current" ]] || continue
    grep -qsxF "$(revision "$link")" "$state/rejected" "$state/rejected-all" && continue
    target=$(readlink -e "$link")
    break
  done
fi
echo "$want" >"$seen"
if [[ -z $target ]]; then
  echo "No earlier generation is left that was not rejected" >&2
  exit 1
fi
nix-env --profile "$profile" --set "$target"
rm -f "$state/previous" "$state/trial"
# The older generation may not define this unit, and switching stops units it
# lacks. Run the switch in its own transient unit so it is not killed midway.
systemd-run --unit="ms-a2-rollback-switch-$(date +%s)" --collect --no-block \
  "$target/bin/switch-to-configuration" switch
echo "Rolling back from $rev to $target"
