#!/usr/bin/env python3
"""usage: fleet-controller.py [<scripts/fleet-controller.py> <scripts/fleet/dotfiles-apply.sh>]"""

import datetime as dt
import importlib.util
import json
import os
import plistlib
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
controller_path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(root, "scripts/fleet-controller.py")
template_path = sys.argv[2] if len(sys.argv) > 2 else os.path.join(root, "scripts/fleet/dotfiles-apply.sh")

spec = importlib.util.spec_from_file_location("controller", controller_path)
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

new = "b" * 40

hosts = [{"id": 1}, {"id": 2}, {"id": 3}]
attempts = {"2": {new: c.MAX_ATTEMPTS}, "3": {new: 1}}
assert c.hosts_to_apply(hosts, {1}, attempts, new) == [3], "in-flight and exhausted hosts must be skipped"

q = c.policy_query(new)
assert f"value = '{new}'" in q and "/var/db/dotfiles.plist" in q

policies = c.baseline_policies(new)
assert c.POLICY_NAME in policies
assert "org-baseline: disk encryption enabled" in policies
assert "org-baseline: firewall enabled" in policies
assert "org-baseline: screen lock enforced" in policies
assert "org-baseline: automatic security updates enabled" in policies
assert "filevault_status != 'on'" in policies["org-baseline: disk encryption enabled"]
assert "grace_period <= 5" in policies["org-baseline: screen lock enforced"]
assert "AutomaticCheckEnabled" in policies["org-baseline: automatic security updates enabled"]

# Stale / unreported host detection (>72h or missing seen_time).
now = dt.datetime(2026, 12, 4, 5, 0, 0, tzinfo=dt.timezone.utc)
all_hosts = [
    {"id": 1, "seen_time": "2026-12-04T04:00:00Z"},
    {"id": 2, "seen_time": "2026-11-30T00:00:00Z"},
    {"id": 3, "seen_time": None},
]
assert c.stale_host_ids(all_hosts, now) == {2, 3}, "stale and never-seen hosts must be flagged"

# Time-bounded exceptions: active vs expired.
active_exc, expired_exc = c.partition_exceptions(
    [
        {"id": "EXP-ACTIVE", "host_id": 4, "policy": c.POLICY_NAME, "expires_on": "2026-12-10"},
        {"id": "EXP-EXPIRED", "host_id": 5, "policy": c.POLICY_NAME, "expires_on": "2026-12-01"},
        {"id": "EXP-BADDATE", "host_id": 6, "policy": c.POLICY_NAME, "expires_on": "invalid"},
    ],
    now.date(),
)
assert active_exc == {("4", c.POLICY_NAME): "EXP-ACTIVE"}
assert [e["id"] for e in expired_exc] == ["EXP-EXPIRED", "EXP-BADDATE"]

# Remediation -> re-verification lifecycle:
# host 10 previously remediating and now passing -> reverified
# host 11 failing and eligible -> dispatched (remediating)
# host 12 failing and exhausted -> exhausted (not dispatched)
# host 13 failing but excepted -> skipped
# host 14 failing and stale -> skipped
to_run, rem_state = c.reconcile_remediation(
    failing_hosts=[{"id": 11}, {"id": 12}, {"id": 13}, {"id": 14}],
    passing_hosts=[{"id": 10}],
    pending_host_ids=set(),
    attempts={"12": {new: c.MAX_ATTEMPTS}},
    remediation_state={
        "10": {"target": new, "status": "remediating"},
        "12": {"target": new, "status": "remediating"},
    },
    sha=new,
    excepted_host_ids={13},
    stale_host_set={14},
)
assert to_run == [11], f"expected only host 11, got {to_run}"
assert rem_state["10"]["status"] == "reverified"
assert rem_state["11"]["status"] == "remediating"
assert rem_state["12"]["status"] == "exhausted"

# Privacy / no-PII guard on compliance summary output.
summary = c.compliance_summary(
    new,
    all_hosts,
    {2, 3},
    {c.POLICY_NAME: {"passing": 1, "failing": 1, "excepted": 1}},
    rem_state,
    expired_exc,
)
serialized = json.dumps(summary)
assert summary["enrolled_hosts"] == 3
assert summary["stale_hosts"] == 2
assert summary["expired_exceptions"] == 2
assert summary["reverified_hosts"] == 1
assert summary["exhausted_hosts"] == 1
for forbidden in ("email", "ip", "hostname", "username", "serial", "secret", "password", "token"):
    assert forbidden not in serialized.lower(), f"summary must not contain {forbidden}"

with open(template_path) as f:
    template = f.read()
assert "@TARGET@" in template
rendered = c.render_script(template, new)
assert "@TARGET@" not in rendered and f'target="{new}"' in rendered
# 書き込み先が policy の参照先と一致する (defaults は .plist を付けて保存する)
assert "defaults write /var/db/dotfiles rev" in rendered

p1 = c.dns_profile("https://x.cloudflare-gateway.com/dns-query")
assert p1 == c.dns_profile("https://x.cloudflare-gateway.com/dns-query"), "profile must be stable across runs"
payload = plistlib.loads(p1)["PayloadContent"][0]
assert payload["PayloadType"] == "com.apple.dnsSettings.managed"
assert payload["DNSSettings"]["ServerURL"].startswith("https://")
assert "ts.net" in payload["OnDemandRules"][0]["ActionParameters"][0]["Domains"]

print("fleet-controller: ok")
