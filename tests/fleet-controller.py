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
all_policy_names = list(policies.keys())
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
dispatched_at = "2026-12-04T04:00:00+00:00"
fresh_after = "2026-12-04T04:30:00Z"
before_dispatch = "2026-12-04T03:30:00Z"
stale_seen = "2026-11-30T00:00:00Z"
future_time = "2026-12-04T05:05:00Z"
future_1s = "2026-12-04T05:00:01Z"
never_policy_ts = "2000-01-01T00:00:00Z"
zero_policy_ts = "0001-01-01T00:00:00Z"

# Policy observation timestamp semantics: policy_updated_at only (never seen_time),
# and missing / sentinel / stale / future / pre-remediation timestamps fail closed.
assert c.observation_time({"id": 1, "seen_time": fresh_after}) is None
assert c.observation_time({"id": 1, "seen_time": fresh_after}, {"id": 1, "seen_time": fresh_after}) is None
assert (
    c.observation_time(
        {"id": 1, "seen_time": fresh_after, "policy_updated_at": fresh_after},
        {"id": 1, "policy_updated_at": None},
    )
    is None
)
assert (
    c.observation_time(
        {"id": 1, "seen_time": fresh_after, "policy_updated_at": fresh_after},
        {"id": 1, "policy_updated_at": "not-a-timestamp"},
    )
    is None
)
assert c.observation_time({"id": 1, "seen_time": fresh_after, "policy_updated_at": never_policy_ts}) is None
assert c.observation_time({"id": 1, "seen_time": fresh_after, "policy_updated_at": zero_policy_ts}) is None
assert c.observation_time({"id": 1, "seen_time": fresh_after, "policy_updated_at": fresh_after}) == c.parse_utc(
    fresh_after
)

assert c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 1, "policy_updated_at": fresh_after},
    now,
    since=dispatched_at,
)
assert c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": dispatched_at},
    {"id": 1, "policy_updated_at": dispatched_at},
    now,
    since=dispatched_at,
)
assert c.is_fresh_observation(
    {"id": 1, "seen_time": now.isoformat(), "policy_updated_at": now.isoformat()},
    {"id": 1, "policy_updated_at": now.isoformat()},
    now,
    since=dispatched_at,
)
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after},
    {"id": 1, "seen_time": fresh_after},
    now,
    since=dispatched_at,
), "missing policy_updated_at must fail closed even when seen_time is fresh"
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": never_policy_ts},
    {"id": 1, "policy_updated_at": never_policy_ts},
    now,
    since=dispatched_at,
), "Fleet NeverTimestamp sentinel must fail closed"
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": stale_seen},
    {"id": 1, "policy_updated_at": stale_seen},
    now,
    since=None,
), "expired policy_updated_at must fail closed even when seen_time is fresh"
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": future_1s},
    {"id": 1, "policy_updated_at": future_1s},
    now,
    since=dispatched_at,
), "future policy_updated_at must fail closed"
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": future_1s, "policy_updated_at": fresh_after},
    {"id": 1, "policy_updated_at": fresh_after},
    now,
    since=dispatched_at,
), "future seen_time must fail closed"
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": before_dispatch},
    {"id": 1, "policy_updated_at": before_dispatch},
    now,
    since=dispatched_at,
), "pre-remediation policy_updated_at must fail closed even when seen_time is fresh"
assert not c.is_fresh_observation(
    {"id": 1, "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 1, "policy_updated_at": fresh_after},
    now,
    since="not-a-timestamp",
), "malformed since must fail closed"

all_hosts = [
    {"id": 1, "platform": "darwin", "seen_time": fresh_after},
    {"id": 2, "platform": "darwin", "seen_time": stale_seen},
    {"id": 3, "platform": "darwin", "seen_time": None},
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


def make_policy_results(passing_map, failing_map=None):
    failing_map = failing_map or {}
    out = {}
    for pname in all_policy_names:
        out[pname] = {
            "passing": [{"id": h} if isinstance(h, int) else h for h in passing_map.get(pname, [])],
            "failing": [{"id": h} if isinstance(h, int) else h for h in failing_map.get(pname, [])],
        }
    return out


# Deploy retry lifecycle is independent from control re-verification:
# host 10: previously deploying, now fresh deploy pass -> deployed (not re-dispatched)
# host 11: failing deploy, eligible -> dispatched (deploying)
# host 12: failing deploy, attempts exhausted -> exhausted (not dispatched)
# host 13: failing deploy, excepted -> skipped
# host 14: failing deploy, stale -> skipped
# host 15: previously deploying, deploy passing BUT stale -> stays stale (not deployed)
# host 16: previously deploying, deploy passing BUT observation predates dispatch -> stays deploying
deploy_hosts = [
    {"id": 10, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 11, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 12, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 13, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 14, "platform": "darwin", "seen_time": stale_seen, "policy_updated_at": stale_seen},
    {"id": 15, "platform": "darwin", "seen_time": stale_seen, "policy_updated_at": stale_seen},
    {"id": 16, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": before_dispatch},
    {"id": 17, "platform": "darwin", "seen_time": fresh_after},
    {"id": 18, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": future_time},
    {"id": 19, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": stale_seen},
]
to_run, dep_state = c.reconcile_deploy(
    failing_hosts=[{"id": 11}, {"id": 12}, {"id": 13}, {"id": 14}],
    passing_hosts=[{"id": 10}, {"id": 15}, {"id": 16}, {"id": 17}, {"id": 18}, {"id": 19}],
    pending_host_ids=set(),
    attempts={"12": {new: c.MAX_ATTEMPTS}},
    deploy_state={
        "10": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
        "12": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
        "15": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
        "16": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
        "17": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
        "18": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
        "19": {"target": new, "status": "deploying", "dispatched_at": dispatched_at},
    },
    sha=new,
    now=now,
    all_hosts=deploy_hosts,
    excepted_host_ids={13},
    stale_host_set={14, 15},
)
assert to_run == [11], f"expected only host 11, got {to_run}"
assert dep_state["10"]["status"] == "deployed"
assert dep_state["11"]["status"] == "deploying"
assert dep_state["12"]["status"] == "exhausted"
assert dep_state["15"]["status"] == "stale"
assert dep_state["16"]["status"] == "deploying"
assert dep_state["17"]["status"] == "deploying", "missing policy_updated_at must keep deploy in progress"
assert dep_state["18"]["status"] == "deploying", "future policy_updated_at must keep deploy in progress"
assert dep_state["19"]["status"] == "deploying", "stale policy_updated_at must keep deploy in progress"

# Control re-verification tests (positive + negative cases):
# host 20: deploy deployed + fresh post-remediation policy_updated_at on ALL 5 policies -> reverified
# host 21: deploy deployed + fresh, BUT disk encryption failing -> reverification_failed (NOT reverified)
# host 22: deploy deployed + fresh, BUT screen lock failing -> reverification_failed (NOT reverified)
# host 23: deploy deployed + all 5 policies passing, BUT host is stale -> stale (NOT reverified)
# host 24: deploy deployed + fresh seen_time + all 5 passing, BUT policy_updated_at predates dispatch -> pending_reverification
# host 25: deploy deployed + 4 policies fresh pass, BUT 1 policy unobserved -> pending_reverification
# host 26: deploy deployed + fresh seen_time, BUT policy_updated_at stale (>72h) -> pending_reverification
# host 27: non-darwin host (0 applicable darwin policies) -> not_applicable (NEVER reverified)
# host 28: previously reverified, now regressed on firewall -> reverification_failed (drops out of reverified)
# host 29: already passing deploy (not in deploy_state), failed screen lock earlier, now all 5 fresh pass -> reverified
# host 31: deploy deployed + fresh seen_time + all 5 passing, BUT policy_updated_at missing -> pending_reverification
# host 32: deploy deployed + fresh seen_time + all 5 passing, BUT policy_updated_at in future -> pending_reverification
# host 33: deploy deployed + fresh seen_time + all 5 passing, BUT policy_updated_at is Fleet NeverTimestamp -> pending_reverification
# host 34: deploy deployed + future seen_time + valid policy_updated_at -> pending_reverification
# host 35: deploy deployed + 4 policies valid, BUT 1 policy response has pre-dispatch policy_updated_at -> pending_reverification
# host 36: deploying + failing policy with fresh seen_time but missing policy_updated_at -> pending_reverification
# host 37: deploying + failing policy with fresh post-dispatch policy_updated_at -> reverification_failed
reverify_hosts = [
    {"id": 20, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 21, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 22, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 23, "platform": "darwin", "seen_time": stale_seen, "policy_updated_at": stale_seen},
    {"id": 24, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": before_dispatch},
    {"id": 25, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 26, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": stale_seen},
    {"id": 27, "platform": "ubuntu", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 28, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 29, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 31, "platform": "darwin", "seen_time": fresh_after},
    {"id": 32, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": future_time},
    {"id": 33, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": never_policy_ts},
    {"id": 34, "platform": "darwin", "seen_time": future_time, "policy_updated_at": fresh_after},
    {"id": 35, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
    {"id": 36, "platform": "darwin", "seen_time": fresh_after},
    {"id": 37, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after},
]
passing_map = {
    c.POLICY_NAME: [20, 21, 22, 23, 24, 25, 26, 28, 29, 31, 32, 33, 34, 35],
    "org-baseline: disk encryption enabled": [20, 22, 23, 24, 25, 26, 28, 29, 31, 32, 33, 34, 35, 36, 37],
    "org-baseline: firewall enabled": [20, 21, 22, 23, 24, 25, 26, 29, 31, 32, 33, 34, 35, 36, 37],
    "org-baseline: screen lock enforced": [
        20,
        21,
        23,
        24,
        26,
        28,
        29,
        31,
        32,
        33,
        34,
        {"id": 35, "policy_updated_at": before_dispatch},
        36,
        37,
    ],
    "org-baseline: automatic security updates enabled": [20, 21, 22, 23, 24, 25, 26, 28, 29, 31, 32, 33, 34, 35, 36, 37],
}
failing_map = {
    c.POLICY_NAME: [36, 37],
    "org-baseline: disk encryption enabled": [21],
    "org-baseline: screen lock enforced": [22],
    "org-baseline: firewall enabled": [28],
}
reverify_deploy_state = {
    str(hid): {"target": new, "status": "deployed", "dispatched_at": dispatched_at}
    for hid in (20, 21, 22, 23, 24, 25, 26, 27, 31, 32, 33, 34, 35)
}
reverify_deploy_state["36"] = {"target": new, "status": "deploying", "dispatched_at": dispatched_at}
reverify_deploy_state["37"] = {"target": new, "status": "deploying", "dispatched_at": dispatched_at}
prev_reverify_state = {
    "28": {"target": new, "status": "reverified", "since": dispatched_at},
    "29": {"target": new, "status": "reverification_failed", "since": dispatched_at},
}
rev_state = c.reconcile_control_reverification(
    reverify_hosts,
    make_policy_results(passing_map, failing_map),
    prev_reverify_state,
    reverify_deploy_state,
    new,
    now,
)

assert rev_state["20"]["status"] == "reverified", rev_state["20"]
assert rev_state["21"]["status"] == "reverification_failed", rev_state["21"]
assert rev_state["21"]["failed_policies"] == ["org-baseline: disk encryption enabled"]
assert rev_state["22"]["status"] == "reverification_failed", rev_state["22"]
assert rev_state["22"]["failed_policies"] == ["org-baseline: screen lock enforced"]
assert rev_state["23"]["status"] == "stale", rev_state["23"]
assert rev_state["24"]["status"] == "pending_reverification", rev_state["24"]
assert len(rev_state["24"]["stale_policies"]) == 5
assert rev_state["25"]["status"] == "pending_reverification", rev_state["25"]
assert rev_state["25"]["missing_policies"] == ["org-baseline: screen lock enforced"]
assert rev_state["26"]["status"] == "pending_reverification", rev_state["26"]
assert rev_state["27"]["status"] == "not_applicable", rev_state["27"]
assert rev_state["28"]["status"] == "reverification_failed", rev_state["28"]
assert rev_state["28"]["since"] == now.isoformat()
assert rev_state["29"]["status"] == "reverified", rev_state["29"]
assert rev_state["31"]["status"] == "pending_reverification", rev_state["31"]
assert len(rev_state["31"]["stale_policies"]) == 5
assert rev_state["32"]["status"] == "pending_reverification", rev_state["32"]
assert len(rev_state["32"]["stale_policies"]) == 5
assert rev_state["33"]["status"] == "pending_reverification", rev_state["33"]
assert rev_state["34"]["status"] == "pending_reverification", rev_state["34"]
assert rev_state["35"]["status"] == "pending_reverification", rev_state["35"]
assert rev_state["35"]["stale_policies"] == ["org-baseline: screen lock enforced"]
assert rev_state["36"]["status"] == "pending_reverification", rev_state["36"]
assert rev_state["37"]["status"] == "reverification_failed", rev_state["37"]

# Regression after reverified requires a fresh policy_updated_at AFTER the regression time.
later = now + dt.timedelta(minutes=10)
post_regression = (now + dt.timedelta(minutes=5)).isoformat()
regressed_recheck = c.reconcile_control_reverification(
    [{"id": 28, "platform": "darwin", "seen_time": post_regression, "policy_updated_at": fresh_after}],
    make_policy_results({pname: [28] for pname in all_policy_names}),
    {"28": rev_state["28"]},
    {},
    new,
    later,
)
assert regressed_recheck["28"]["status"] == "pending_reverification", regressed_recheck["28"]

regressed_recovered = c.reconcile_control_reverification(
    [{"id": 28, "platform": "darwin", "seen_time": post_regression, "policy_updated_at": post_regression}],
    make_policy_results({pname: [28] for pname in all_policy_names}),
    {"28": rev_state["28"]},
    {},
    new,
    later,
)
assert regressed_recovered["28"]["status"] == "reverified", regressed_recovered["28"]

# Negative: if policy_results omits org-baseline policies and only includes deploy SHA, MUST NOT reverify.
deploy_only_rev = c.reconcile_control_reverification(
    [{"id": 30, "platform": "darwin", "seen_time": fresh_after, "policy_updated_at": fresh_after}],
    {c.POLICY_NAME: {"passing": [{"id": 30}], "failing": []}},
    {},
    {"30": {"target": new, "status": "deployed", "dispatched_at": dispatched_at}},
    new,
    now,
)
assert deploy_only_rev["30"]["status"] == "pending_reverification", deploy_only_rev["30"]
assert len(deploy_only_rev["30"]["missing_policies"]) == 4

# Privacy / no-PII guard on compliance summary output.
summary = c.compliance_summary(
    new,
    reverify_hosts,
    {23},
    {c.POLICY_NAME: {"passing": 14, "failing": 2, "excepted": 0}},
    dep_state,
    rev_state,
    expired_exc,
)
serialized = json.dumps(summary)
assert summary["enrolled_hosts"] == 17
assert summary["stale_hosts"] == 1
assert summary["expired_exceptions"] == 2
assert summary["reverified_hosts"] == 2
assert summary["reverification_failed_hosts"] == 4
assert summary["pending_reverification_hosts"] == 9
assert summary["deploy_exhausted_hosts"] == 1
assert summary["exhausted_hosts"] == 1
for forbidden in ("email", "ip", "hostname", "username", "serial", "secret", "password", "token"):
    assert forbidden not in serialized.lower(), f"summary must not contain {forbidden}"

# Applied revision reconciliation: match / mismatch / unverified.
old = "a" * 40
assert c.classify_applied_revision(new, new, new) == "match"
assert c.classify_applied_revision(new, old, new) == "mismatch"
assert c.classify_applied_revision(new, new, old) == "mismatch"
assert c.classify_applied_revision(None, new, new) == "unverified", "no verified main commit"
assert c.classify_applied_revision(new, None, new) == "unverified", "host reported no revision"
assert c.classify_applied_revision(new, new, new, fresh=False) == "unverified", "stale observation"
drift = c.deploy_drift(new, [{"id": 1}, {"id": 2}, {"id": 3}, {"id": 4}], [{"id": 1}], [{"id": 2}, {"id": 4}], {4})
assert drift == {"match": [1], "mismatch": [2], "unverified": [3, 4]}, drift
assert c.deploy_drift(None, [{"id": 1}], [{"id": 1}], [], set())["unverified"] == [1]
assert c.compliance_summary(new, [], set(), {}, {}, {}, [], drift)["applied_revision"] == {
    "match": 1,
    "mismatch": 1,
    "unverified": 2,
}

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

# Audit log export: only activities newer than the last exported id, oldest first, across pages.
acts = [{"id": 5, "type": "b"}, {"id": 3, "type": "a"}, {"id": 7, "type": "c"}, {"type": "no-id"}]
assert [a["id"] for a in c.new_activities(acts, None)] == [3, 5, 7]
assert [a["id"] for a in c.new_activities(acts, 5)] == [7]
assert c.new_activities(acts, 7) == []


class FakeActivityFleet:
    def __init__(self, items):
        self.items = items
        self.paths = []

    def call(self, method, path, body=None, files=None):
        assert method == "GET" and path.startswith("/api/v1/fleet/activities?")
        self.paths.append(path)
        q = dict(kv.split("=") for kv in path.split("?", 1)[1].split("&"))
        per_page, page = int(q["per_page"]), int(q["page"])
        batch = self.items[page * per_page : (page + 1) * per_page]
        return {"activities": batch, "meta": {"has_next_results": (page + 1) * per_page < len(self.items)}}


import contextlib
import io

fake = FakeActivityFleet([{"id": i, "type": "t"} for i in range(1, 6)])
out = io.StringIO()
with contextlib.redirect_stdout(out):
    assert c.export_activities(fake, 2, per_page=2) == 5
lines = out.getvalue().splitlines()
assert [json.loads(l.split(" ", 1)[1])["id"] for l in lines] == [3, 4, 5], lines
assert all(l.startswith("fleet-activity ") for l in lines)
assert len(fake.paths) == 3
out = io.StringIO()
with contextlib.redirect_stdout(out):
    assert c.export_activities(FakeActivityFleet([]), 9) == 9, "no activities keeps the cursor"
assert out.getvalue() == ""
