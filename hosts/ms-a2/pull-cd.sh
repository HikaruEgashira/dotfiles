#!/usr/bin/env bash
set -euo pipefail
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
profile=/nix/var/nix/profiles/system

# Chained, because `set -e` does nothing inside a function whose result is tested.
restore() {
  old=$(readlink -e previous) &&
    nix-env --profile "$profile" --set "$old" &&
    "$old/bin/switch-to-configuration" switch &&
    rm previous
}
# rejected-all holds every rejected revision; rollback.sh appends to it and skips those generations.
# rejected holds the last one alone, in the form that the generations of dotfiles read.
reject() {
  cat rejected >>rejected-all 2>/dev/null || true
  echo "$1" | tee -a rejected-all >rejected
  rm -f trial
}
# A restart after an interrupted trial must restore the previous boot entry.
if [[ -L previous ]]; then
  restore
fi

if [[ ! -d source/.git ]]; then
  git init --quiet source
fi
# Whatever breaks in the way to the repository, this stops here and the current generation keeps running.
fallback=
if ! ms-a2-source fetch source; then
  # Set only in the last generation of a former repository, which follows that one until this one can be read.
  [[ -n ${MS_A2_FALLBACK_SOURCE:-} ]] || exit 1
  fallback=yes
  MS_A2_SOURCE_CONFIG=$MS_A2_FALLBACK_SOURCE ms-a2-source fetch source
fi
rev=$(git -C source rev-parse 'FETCH_HEAD^{commit}')
git -C source checkout --quiet --detach "$rev"
if [[ -f applied && $(cat applied) == "$rev" && $(/run/current-system/sw/bin/nixos-version --configuration-revision) == "$rev" && $(readlink -f "$profile") == "$(readlink -f /run/current-system)" ]]; then
  exit 0
fi
if grep -qsxF "$rev" rejected rejected-all; then
  echo "Previously failed revision $rev. Awaiting a main update."
  exit 1
fi
# trial holds a revision that was activated without a verdict and how often. An outage gives none, and neither does
# a revision that stops the host or this script, so the number of attempts is limited.
max_trials=3
trials=0
if [[ -f trial && $(head -n1 trial) == "$rev" ]]; then
  trials=$(sed -n 2p trial)
fi
if ((trials >= max_trials)); then
  echo "$rev was activated $trials times without passing. Awaiting a main update." >&2
  reject "$rev"
  exit 1
fi
candidate=$(nix build --no-update-lock-file --out-link candidate --print-out-paths \
  "git+file://$PWD/source?rev=$rev&shallow=1#nixosConfigurations.ms-a2.config.system.build.toplevel")
old=$(readlink -e /run/current-system)
[[ $old == "$(readlink -e "$profile")" ]]
# Prefer a quiet moment, but never starve: shared jobs run almost continuously,
# and an unbounded wait kept ms-a2 on a stale generation for days. Jobs are
# transient systemd-run units, which switch-to-configuration leaves running, so
# activation proceeds once the revision has waited max_defer seconds.
max_defer=${MS_A2_PULL_CD_MAX_DEFER:-180}
if [[ ! -f deferred || $(head -n1 deferred) != "$rev" ]]; then
  printf '%s\n%s\n' "$rev" "$(date +%s)" >deferred
fi
waited=$(($(date +%s) - $(sed -n 2p deferred)))
if [[ -n $(systemctl list-units --type=service --state=activating,active,deactivating --no-legend 'gh-job-*') ]]; then
  if ((waited < max_defer)); then
    echo "Deferring $rev while shared jobs are active (${waited}s of ${max_defer}s)"
    exit 0
  fi
  echo "Activating $rev alongside shared jobs after ${waited}s"
fi
# source_ready below needs a new token. Without one now, an outage would be blamed on the new generation.
if [[ -z $fallback ]] && ! ms-a2-source check; then
  echo "No new token can be borrowed now. $rev is tried again later." >&2
  exit 1
fi
"$candidate/bin/switch-to-configuration" dry-activate >plan 2>&1
cat plan
# Dropping a service from main means stopping it; the trial below does that, so only name it at warning priority.
while read -r unit _; do
  [[ -n $unit ]] || continue
  if [[ -e "$old/etc/systemd/system/$unit" && ! -e "$candidate/etc/systemd/system/$unit" ]]; then
    echo "<4>Stopping $unit: $rev no longer declares it"
  fi
done < <(systemctl list-units --no-legend --plain --type=service --state=active)
printf '%s\n%s\n' "$rev" "$((trials + 1))" >trial
ln -s "$old" previous
tailscale_ready() {
  local attempt
  for attempt in {1..6}; do
    if systemctl is-active --quiet tailscaled.service; then
      return 0
    fi
    if ((attempt < 6)); then sleep 5; fi
  done
  echo "tailscaled.service did not become active" >&2
  return 1
}

# The next fix arrives only if the new generation can still fetch its repository, so prove that with a new token
# before keeping it.
unfetchable=
source_ready() {
  [[ -z $fallback ]] || return 0
  # A former repository's generation has no such command (docs/cutover.md); the invariants check keeps it in this one.
  [[ -e $candidate/sw/bin/ms-a2-source ]] || return 0
  can_fetch "$candidate/sw/bin/ms-a2-source" 3 && return 0
  echo "$rev cannot fetch its own repository" >&2
  unfetchable=yes
  return 1
}
can_fetch() {
  local attempt
  for ((attempt = 1; attempt <= $2; attempt++)); do
    if "$1" check; then return 0; fi
    if ((attempt < $2)); then sleep 10; fi
  done
  return 1
}

if "$candidate/bin/switch-to-configuration" test &&
  [[ $(readlink -e /run/current-system) == "$candidate" ]] &&
  systemctl is-active --quiet multi-user.target &&
  tailscale_ready &&
  systemctl is-active --quiet gh-runner-dispatcher.service &&
  systemctl is-active --quiet ms-a2-pull-cd.timer &&
  source_ready &&
  nix-env --profile "$profile" --set "$candidate" &&
  "$candidate/bin/switch-to-configuration" boot; then
  echo "$rev" >applied.tmp
  mv applied.tmp applied
  rm -f previous trial
  echo "Applied $rev $candidate"
elif [[ -z $unfetchable ]]; then
  reject "$rev"
  restore
  exit 1
else
  # Ask the old generation only once it runs again: on the new one, a network that the new one broke looks like an
  # outage. When the old one cannot fetch either, AWS or GitHub is at fault, and the revision gets another trial.
  if restore && ! can_fetch ms-a2-source 6; then
    echo "The repository is unreachable from the old generation too. $rev is tried again later." >&2
  else
    reject "$rev"
  fi
  exit 1
fi
