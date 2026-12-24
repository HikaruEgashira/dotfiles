# .[0] = live の settings.json、.[1] = 宣言した設定。
# allow は宣言で置き換える。live に残すと、sandbox 内の agent が足した許可が再適用後も消えない。
# ask と deny は制限を強めるだけなので live の項目も残す。
.[0] as $live | .[1] as $m
| ($live * ($m | del(.permissions)))
| .permissions = (($live.permissions // {}) + {
    allow: $m.permissions.allow,
    ask: ((($live.permissions.ask // []) + $m.permissions.ask) | unique),
    deny: ((($live.permissions.deny // []) + $m.permissions.deny) | unique)
  })
# #513 retired this managed ask rule, but it may remain in settings written by earlier activations.
| .permissions.ask -= ["command(nix run .#switch)"]
