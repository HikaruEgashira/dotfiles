def transition($old; $value; $continuous):
  ($continuous and $old.state == $value) as $same |
  ($value == "unknown" or $value == "observer-offline") as $unknown |
  (if $unknown or $value=="ok" then 0 elif $same then ($old.misses // 0)+1 else 1 end) as $miss |
  (if $value!="ok" then 0 elif $same then ($old.successes // 0)+1 else 1 end) as $success |
  {state:$value, misses:$miss, successes:$success,
   event:(if $unknown then "unobserved" elif $value=="ok" then
        if $old.active_alert then (if $success>=2 then "recovered" else "recovering" end) else "healthy" end
      elif $miss>=3 then "alert" else "miss" end),
   active_alert:(if $success>=2 then null elif $miss>=3 then $value else $old.active_alert end)};
. as $old | ($now - ($old.epoch // $now)) as $gap |
($gap >= 0 and $gap <= 180) as $continuous |
{time:($now | todateiso8601), epoch:$now, checks:(
  {tailscale:$ts, t3:$http, "ms-a2":$peer, sleep:$sleep, "sleep-config":$sleepcfg, "air-observer":$air} |
  with_entries(.value=transition($old.checks[.key]; .value; $continuous))
)} + (if $continuous then {} else {observation_gap_seconds:$gap} end)
