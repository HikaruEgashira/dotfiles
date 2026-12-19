# 入力: $now (epoch), $target, $sample, $old (直前の state.json を 0..1 件)
# 判定: 同じ異常が 3 回連続で障害、正常が 2 回連続で回復。150 秒を超える空白は連続とみなさない。
# DERP 経由の応答 (relay) は正常扱い。observer / unknown は対象の判定に使わず観測欠落として扱う。
($old[0] // {}) as $o
| (($now > ($o.epoch // 0)) and (($now - ($o.epoch // 0)) <= 150)) as $continuous
| (if $sample == "relay" then "ok" else $sample end) as $s
| (if $continuous and ($o.state // null) == $s then ($o.consecutive // 0) + 1 else 1 end) as $n
| {epoch: $now, time: ($now | todateiso8601), target: $target, sample: $sample, state: $s,
   consecutive: $n, incident: ($o.incident // null), gap: ($o.gap // false), changes: [], decision: "observe"}
| if $s == "observer" or $s == "unknown" then
    .decision = "no-target-decision"
    | if $n >= 3 and (.gap | not) then .gap = true | .changes += [$target + " monitoring unavailable (" + $s + ")"] else . end
  else
    (if .gap and $n >= 2 then .gap = false | .changes += [$target + " monitoring restored"] else . end)
    | if $s == "ok" then
        if .incident != null then
          if $n >= 2 then .changes += [$target + " recovered from " + .incident] | .incident = null | .decision = "recovered"
          else .decision = "confirm-recovery" end
        else .decision = "healthy" end
      elif $n >= 3 then
        if .incident != $s then .incident = $s | .decision = "investigate" | .changes += [$target + " investigate " + $s]
        else .decision = "ongoing" end
      else . end
  end
