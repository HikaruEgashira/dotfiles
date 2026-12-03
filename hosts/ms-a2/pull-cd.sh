#!/usr/bin/env bash
set -euo pipefail
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
repo=https://github.com/HikaruEgashira/dotfiles.git
profile=/nix/var/nix/profiles/system

# A restart after an interrupted trial must restore the previous boot entry.
restore() {
  old=$(readlink -e previous)
  nix-env --profile "$profile" --set "$old"
  "$old/bin/switch-to-configuration" switch
  rm previous
}
if [[ -L previous ]]; then
  restore
fi

if [[ ! -d source/.git ]]; then
  git init --quiet source
fi
git -C source fetch --quiet --depth=1 "$repo" refs/heads/main
rev=$(git -C source rev-parse 'FETCH_HEAD^{commit}')
git -C source checkout --quiet --detach "$rev"
if [[ -f applied && $(cat applied) == "$rev" && $(/run/current-system/sw/bin/nixos-version --configuration-revision) == "$rev" && $(readlink -f "$profile") == "$(readlink -f /run/current-system)" ]]; then
  exit 0
fi
if [[ -f rejected && $(cat rejected) == "$rev" ]]; then
  echo "Previously failed revision $rev. Awaiting a main update."
  exit 1
fi
candidate=$(nix build --no-update-lock-file --out-link candidate --print-out-paths \
  "git+file://$PWD/source?rev=$rev&shallow=1#nixosConfigurations.ms-a2.config.system.build.toplevel")
old=$(readlink -e /run/current-system)
[[ $old == "$(readlink -e "$profile")" ]]
# Defer activation while shared runner jobs are executing.
if [[ -n $(systemctl list-units --type=service --state=activating,active,deactivating --no-legend 'gh-job-*') ]]; then
  echo "Deferring $rev while shared jobs are active"
  exit 0
fi
"$candidate/bin/switch-to-configuration" dry-activate >plan 2>&1
cat plan
# A main change can remove a live host service. Require explicit reconciliation
# of that drift before allowing a generation switch.
while read -r unit _; do
  [[ -n $unit ]] || continue
  if [[ -e "$old/etc/systemd/system/$unit" && ! -e "$candidate/etc/systemd/system/$unit" ]]; then
    echo "Deferring $rev to preserve active unit $unit"
    exit 0
  fi
done < <(systemctl list-units --no-legend --plain --type=service --state=active)
ln -s "$old" previous
if "$candidate/bin/switch-to-configuration" test &&
  [[ $(readlink -e /run/current-system) == "$candidate" ]] &&
  systemctl is-active --quiet multi-user.target &&
  systemctl is-active --quiet gh-runner-dispatcher.service &&
  systemctl is-active --quiet ms-a2-pull-cd.timer &&
  nix-env --profile "$profile" --set "$candidate" &&
  "$candidate/bin/switch-to-configuration" boot; then
  echo "$rev" >applied.tmp
  mv applied.tmp applied
  rm previous
  echo "Applied $rev $candidate"
else
  echo "$rev" >rejected
  restore
  exit 1
fi
