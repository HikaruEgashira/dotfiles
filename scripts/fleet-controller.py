#!/usr/bin/env python3
"""Reconcile Fleet with the dotfiles deploy branch and org baseline policies using only Fleet Free APIs.

Fleet Free has no policy-triggered scripts, so this loop reads the deploy branch
(CI advances it after main passes checks and the deploy environment is approved),
keeps policies that verify each Mac's applied commit and organizational baseline
posture (disk encryption, firewall, screen lock, automatic security updates), tracks
unreported/stale hosts and time-bounded exceptions, and runs and re-verifies the
apply script on failing Macs.
With MDM on, it also keeps the DNS profile installed. Fleet activities (the audit log)
are copied to stdout as `fleet-activity <json>` lines so they outlive a compromised server.

usage: fleet-controller.py <state-dir> <api-url> <public-url> <apply-script-template> <enroll-export-path>
"""

import datetime as dt
import grp
import json
import os
import plistlib
import secrets
import subprocess
import sys
import urllib.error
import urllib.request
import uuid

REPO = "HikaruEgashira/dotfiles"
POLICY_NAME = "dotfiles: applied approved deploy"
SCRIPT_NAME = "dotfiles-apply.sh"
DNS_PROFILE_NAME = "Encrypted DNS"
MAX_ATTEMPTS = 3
SCRIPT_TIMEOUT_S = 3600
STALE_HOST_HOURS = 72
MAX_SCREENLOCK_GRACE_S = 5
ACTIVITY_PAGE_SIZE = 100
# Fleet stores 2000-01-01T00:00:00Z (NeverTimestamp) until a host has actually evaluated policies.
NEVER_TIMESTAMP = dt.datetime(2000, 1, 1, tzinfo=dt.timezone.utc)

ORG_BASELINE_POLICIES = {
    "org-baseline: disk encryption enabled": (
        "SELECT 1 WHERE EXISTS (SELECT 1 FROM mounts WHERE path = '/System/Volumes/Data') "
        "AND NOT EXISTS (SELECT 1 FROM mounts m LEFT JOIN disk_encryption d ON d.name = m.device "
        "WHERE m.path = '/System/Volumes/Data' "
        "AND (d.encrypted IS NULL OR d.encrypted != 1 OR d.filevault_status != 'on'));"
    ),
    "org-baseline: firewall enabled": (
        "SELECT 1 FROM alf WHERE global_state >= 1 AND stealth_enabled = 1;"
    ),
    "org-baseline: screen lock enforced": (
        f"SELECT 1 FROM screenlock WHERE enabled = 1 AND grace_period >= 0 AND grace_period <= {MAX_SCREENLOCK_GRACE_S};"
    ),
    "org-baseline: automatic security updates enabled": (
        "SELECT 1 WHERE (SELECT COUNT(DISTINCT key) FROM plist "
        "WHERE path = '/Library/Preferences/com.apple.SoftwareUpdate.plist' "
        "AND key IN ('AutomaticCheckEnabled', 'AutomaticDownload', 'CriticalUpdateInstall') "
        "AND value = '1') = 3;"
    ),
}


def policy_query(sha):
    return f"SELECT 1 FROM plist WHERE path = '/var/db/dotfiles.plist' AND key = 'rev' AND value = '{sha}';"


def baseline_policies(sha):
    policies = {POLICY_NAME: policy_query(sha)}
    policies.update(ORG_BASELINE_POLICIES)
    return policies


def baseline_policy_platforms(sha):
    return {name: "darwin" for name in baseline_policies(sha)}


def render_script(template, sha):
    return template.replace("@TARGET@", sha)


def parse_utc(value):
    if not value or not isinstance(value, str):
        return None
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(value)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def stale_host_ids(hosts, now, max_age_hours=STALE_HOST_HOURS):
    """Return IDs of enrolled hosts that have never reported or exceed the staleness SLA."""
    stale = set()
    for host in hosts:
        seen = parse_utc(host.get("seen_time"))
        if seen is None or (now - seen).total_seconds() > max_age_hours * 3600:
            stale.add(host["id"])
    return stale


def applicable_policies_for_host(host, policy_names, policy_platforms=None):
    """Return the subset of policy_names applicable to host's platform."""
    platforms = policy_platforms or {}
    host_platform = (host.get("platform") or "").lower()
    applicable = []
    for name in policy_names:
        policy_platform = (platforms.get(name) or "darwin").lower()
        if not policy_platform or policy_platform == "all":
            applicable.append(name)
        elif not host_platform:
            # プラットフォーム不明時は取りこぼさないよう適用対象に含める
            applicable.append(name)
        elif host_platform == policy_platform:
            applicable.append(name)
    return applicable


def classify_applied_revision(verified_sha, applied_rev, applied_sha, fresh=True):
    """Compare a host's applied flake revision and applied_sha with main's verified commit.

    Returns "unverified" when main has no verified commit, the host has not reported a
    fresh observation, or either applied value is missing; "match" when both equal the
    verified commit; otherwise "mismatch".
    """
    if not verified_sha or not fresh or not applied_rev or not applied_sha:
        return "unverified"
    if applied_rev == verified_sha and applied_sha == verified_sha:
        return "match"
    return "mismatch"


def deploy_drift(verified_sha, all_hosts, deploy_passing, deploy_failing, stale_ids):
    """Classify each host by the deploy policy, which pins rev to the verified commit; returns host ids per verdict."""
    passing = {h["id"] for h in deploy_passing}
    failing = {h["id"] for h in deploy_failing}
    result = {"match": [], "mismatch": [], "unverified": []}
    for h in all_hosts:
        hid = h["id"]
        reported = hid in passing or hid in failing
        applied = verified_sha if hid in passing else None
        verdict = classify_applied_revision(
            verified_sha, applied, applied, fresh=reported and hid not in stale_ids
        )
        if verdict == "unverified" and hid in failing and hid not in stale_ids:
            verdict = "mismatch"
        result[verdict].append(hid)
    return result


def observation_time(host, policy_host=None):
    """Return the UTC policy evaluation timestamp (policy_updated_at), never seen_time."""
    if policy_host is not None and "policy_updated_at" in policy_host:
        obs_raw = policy_host.get("policy_updated_at")
    elif host is not None:
        obs_raw = host.get("policy_updated_at")
    else:
        return None
    obs = parse_utc(obs_raw)
    if obs is None or obs <= NEVER_TIMESTAMP:
        return None
    return obs


def is_fresh_observation(host, policy_host, now, since=None, max_age_hours=STALE_HOST_HOURS):
    """Return True only when host check-in and policy evaluation timestamps are present, not future, fresh, and >= since."""
    if host is None:
        return False
    host_seen = parse_utc(host.get("seen_time"))
    if host_seen is None or host_seen > now or (now - host_seen).total_seconds() > max_age_hours * 3600:
        return False
    obs_time = observation_time(host, policy_host)
    if obs_time is None or obs_time > now or (now - obs_time).total_seconds() > max_age_hours * 3600:
        return False
    if since is not None:
        if isinstance(since, str):
            since_dt = parse_utc(since)
        elif isinstance(since, dt.datetime):
            since_dt = since.replace(tzinfo=dt.timezone.utc) if since.tzinfo is None else since.astimezone(dt.timezone.utc)
        else:
            since_dt = None
        if since_dt is None or obs_time < since_dt:
            return False
    return True


def partition_exceptions(raw_exceptions, now_date):
    """Split time-bounded exceptions into active {(host_id, policy_name): id} and expired entries."""
    active = {}
    expired = []
    for exc in raw_exceptions or []:
        exp_raw = exc.get("expires_on", "")
        try:
            exp_date = dt.date.fromisoformat(exp_raw)
        except ValueError:
            expired.append(exc)
            continue
        if exp_date < now_date:
            expired.append(exc)
            continue
        hid = exc.get("host_id")
        policy = exc.get("policy")
        if hid is not None and policy:
            active[(str(hid), policy)] = exc.get("id", "unnamed")
    return active, expired


def hosts_to_apply(failing_hosts, pending_host_ids, attempts, sha, excluded_host_ids=None):
    """Failing Macs without a run in flight, not excluded, and under the retry cap for this commit."""
    excluded = excluded_host_ids or set()
    out = []
    for host in failing_hosts:
        hid = str(host["id"])
        if host["id"] in pending_host_ids or host["id"] in excluded or hid in excluded:
            continue
        if attempts.get(hid, {}).get(sha, 0) >= MAX_ATTEMPTS:
            continue
        out.append(host["id"])
    return out


def reconcile_deploy(
    failing_hosts,
    passing_hosts,
    pending_host_ids,
    attempts,
    deploy_state,
    sha,
    now,
    all_hosts=None,
    excepted_host_ids=None,
    stale_host_set=None,
    max_age_hours=STALE_HOST_HOURS,
):
    """Track deploy script retries for POLICY_NAME independently from control re-verification."""
    excepted = {str(h) for h in (excepted_host_ids or set())}
    stale = {str(h) for h in (stale_host_set or set())}
    hosts_by_id = {str(h["id"]): h for h in (all_hosts or [])}
    passing_by_id = {str(h["id"]): h for h in passing_hosts}
    failing_ids = {str(h["id"]) for h in failing_hosts}
    pending_ids = {str(h) for h in pending_host_ids}

    new_state = {}
    for hid, entry in (deploy_state or {}).items():
        if entry.get("target") != sha:
            continue
        dispatched_at = entry.get("dispatched_at")
        base = {"target": sha}
        if dispatched_at:
            base["dispatched_at"] = dispatched_at
        if hid in stale:
            new_state[hid] = {**base, "status": "stale"}
        elif hid in failing_ids:
            if hid in pending_ids:
                new_state[hid] = {**base, "status": "deploying"}
            elif attempts.get(hid, {}).get(sha, 0) >= MAX_ATTEMPTS:
                new_state[hid] = {**base, "status": "exhausted"}
            elif hid in excepted:
                new_state[hid] = {**base, "status": "excepted"}
            else:
                new_state[hid] = {**base, "status": "retry_needed"}
        elif hid in passing_by_id:
            host = hosts_by_id.get(hid, passing_by_id[hid])
            if is_fresh_observation(host, passing_by_id[hid], now, since=dispatched_at, max_age_hours=max_age_hours):
                new_state[hid] = {**base, "status": "deployed"}
            else:
                new_state[hid] = {**base, "status": "deploying"}
        else:
            new_state[hid] = {**base, "status": entry.get("status", "deploying")}

    for host in failing_hosts:
        hid = str(host["id"])
        if hid not in new_state and hid not in stale and hid not in excepted and hid not in pending_ids:
            if attempts.get(hid, {}).get(sha, 0) >= MAX_ATTEMPTS:
                new_state[hid] = {"target": sha, "status": "exhausted"}

    to_run = hosts_to_apply(
        failing_hosts,
        pending_host_ids,
        attempts,
        sha,
        excluded_host_ids=excepted | stale,
    )
    for hid in to_run:
        new_state[str(hid)] = {"target": sha, "status": "deploying", "dispatched_at": now.isoformat()}
    return to_run, new_state


def reconcile_control_reverification(
    all_hosts,
    policy_results,
    reverification_state,
    deploy_state,
    sha,
    now,
    stale_host_set=None,
    policy_platforms=None,
    max_age_hours=STALE_HOST_HOURS,
):
    """Mark a host reverified only when all applicable policies have fresh passing observations."""
    stale = {
        str(h)
        for h in (stale_host_set if stale_host_set is not None else stale_host_ids(all_hosts, now, max_age_hours))
    }
    hosts_by_id = {str(h["id"]): h for h in all_hosts}
    platforms = policy_platforms if policy_platforms is not None else baseline_policy_platforms(sha)
    expected_policies = list(platforms.keys())

    passing_by_policy = {}
    failing_by_policy = {}
    for name in expected_policies:
        res = (policy_results or {}).get(name) or {}
        passing_by_policy[name] = {str(h["id"]): h for h in (res.get("passing") or [])}
        failing_by_policy[name] = {str(h["id"]): h for h in (res.get("failing") or [])}

    tracked_ids = set()
    for hid, entry in (reverification_state or {}).items():
        if entry.get("target") == sha:
            tracked_ids.add(str(hid))
    for hid, entry in (deploy_state or {}).items():
        if entry.get("target") == sha:
            tracked_ids.add(str(hid))
    for host in all_hosts:
        hid = str(host["id"])
        for pname in applicable_policies_for_host(host, expected_policies, platforms):
            if hid in failing_by_policy[pname]:
                tracked_ids.add(hid)
                break

    new_state = {}
    for hid in sorted(tracked_ids):
        prev_entry = (reverification_state or {}).get(hid) or {}
        if prev_entry.get("target") != sha:
            prev_entry = {}
        dep_entry = (deploy_state or {}).get(hid) or {}
        if dep_entry.get("target") != sha:
            dep_entry = {}

        since_candidates = [parse_utc(prev_entry.get("since")), parse_utc(dep_entry.get("dispatched_at"))]
        since_dt = max((t for t in since_candidates if t is not None), default=now)
        since_str = since_dt.isoformat()

        host = hosts_by_id.get(hid)
        if host is None:
            new_state[hid] = {"target": sha, "status": "unobserved", "since": since_str}
            continue

        applicable = applicable_policies_for_host(host, expected_policies, platforms)
        if not applicable:
            new_state[hid] = {"target": sha, "status": "not_applicable", "since": since_str}
            continue

        failed_policies = []
        missing_policies = []
        stale_policies = []
        for pname in applicable:
            if hid in failing_by_policy[pname]:
                failed_policies.append(pname)
            elif hid in passing_by_policy[pname]:
                if hid in stale or not is_fresh_observation(
                    host, passing_by_policy[pname][hid], now, since=since_dt, max_age_hours=max_age_hours
                ):
                    stale_policies.append(pname)
            else:
                missing_policies.append(pname)

        dispatched_dt = parse_utc(dep_entry.get("dispatched_at"))
        if hid in stale:
            status = "stale"
        elif failed_policies:
            has_fresh_post_dispatch_failure = dispatched_dt is not None and any(
                is_fresh_observation(
                    host, failing_by_policy[pname][hid], now, since=dispatched_dt, max_age_hours=max_age_hours
                )
                for pname in failed_policies
            )
            if dep_entry.get("status") == "deploying" and dispatched_dt is not None and not has_fresh_post_dispatch_failure:
                status = "pending_reverification"
            else:
                status = "reverification_failed"
        elif missing_policies or stale_policies:
            status = "pending_reverification"
        else:
            status = "reverified"

        if prev_entry.get("status") == "reverified" and status != "reverified":
            # 再検証済みからの劣化・陳腐化後は、劣化検知以降の新しい観測だけを合格とみなす
            since_str = now.isoformat()

        entry = {"target": sha, "status": status, "since": since_str}
        if failed_policies:
            entry["failed_policies"] = sorted(failed_policies)
        if missing_policies:
            entry["missing_policies"] = sorted(missing_policies)
        if stale_policies:
            entry["stale_policies"] = sorted(stale_policies)
        new_state[hid] = entry

    return new_state


def compliance_summary(
    sha,
    all_hosts,
    stale_ids,
    policy_stats,
    deploy_state,
    reverification_state,
    expired_exceptions,
    drift=None,
):
    """Build a non-PII, non-secret compliance summary for logging."""
    deploy_exhausted = sum(1 for v in deploy_state.values() if v.get("status") == "exhausted")
    return {
        "target_sha": sha,
        "enrolled_hosts": len(all_hosts),
        "stale_hosts": len(stale_ids),
        "expired_exceptions": len(expired_exceptions),
        "deploy_in_progress_hosts": sum(1 for v in deploy_state.values() if v.get("status") == "deploying"),
        "deploy_exhausted_hosts": deploy_exhausted,
        "exhausted_hosts": deploy_exhausted,
        "reverified_hosts": sum(1 for v in reverification_state.values() if v.get("status") == "reverified"),
        "reverification_failed_hosts": sum(
            1 for v in reverification_state.values() if v.get("status") == "reverification_failed"
        ),
        "pending_reverification_hosts": sum(
            1 for v in reverification_state.values() if v.get("status") == "pending_reverification"
        ),
        "policies": policy_stats,
        "applied_revision": {k: len(v) for k, v in (drift or {}).items()},
    }


def dns_profile(doh_url):
    # uuid5 keeps the payload byte-identical across runs, so Fleet does not resend it
    ns = uuid.uuid5(uuid.NAMESPACE_URL, doh_url)
    payload = {
        "PayloadContent": [
            {
                "DNSSettings": {"DNSProtocol": "HTTPS", "ServerURL": doh_url},
                # MagicDNS と captive portal は system resolver に任せる
                "OnDemandRules": [
                    {
                        "Action": "EvaluateConnection",
                        "ActionParameters": [
                            {"DomainAction": "NeverConnect", "Domains": ["ts.net", "captive.apple.com"]}
                        ],
                    },
                    {"Action": "Connect"},
                ],
                "PayloadDisplayName": DNS_PROFILE_NAME,
                "PayloadIdentifier": "dev.egahika.dns.settings",
                "PayloadType": "com.apple.dnsSettings.managed",
                "PayloadUUID": str(uuid.uuid5(ns, "settings")).upper(),
                "PayloadVersion": 1,
            }
        ],
        "PayloadDisplayName": DNS_PROFILE_NAME,
        "PayloadIdentifier": "dev.egahika.dns",
        "PayloadType": "Configuration",
        "PayloadUUID": str(uuid.uuid5(ns, "profile")).upper(),
        "PayloadVersion": 1,
    }
    return plistlib.dumps(payload)


class Fleet:
    def __init__(self, url, token=None):
        self.url = url.rstrip("/")
        self.token = token

    def call(self, method, path, body=None, files=None):
        headers = {}
        data = None
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        if files is not None:
            boundary = secrets.token_hex(16)
            parts = []
            for field, (name, content) in files.items():
                parts.append(
                    f'--{boundary}\r\nContent-Disposition: form-data; name="{field}"; filename="{name}"\r\n'
                    "Content-Type: application/octet-stream\r\n\r\n".encode() + content + b"\r\n"
                )
            data = b"".join(parts) + f"--{boundary}--\r\n".encode()
            headers["Content-Type"] = f"multipart/form-data; boundary={boundary}"
        elif body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(self.url + path, data=data, method=method, headers=headers)
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            return json.loads(raw) if raw and resp.headers.get_content_type() == "application/json" else raw


def deploy_sha():
    # git の smart HTTP は REST API のレート制限を受けない
    out = subprocess.run(
        ["git", "ls-remote", f"https://github.com/{REPO}", "refs/heads/deploy"],
        check=True,
        capture_output=True,
        text=True,
        timeout=60,
    ).stdout.split()
    return out[0] if out else None


def read(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except FileNotFoundError:
        return default


def write_private(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)


def ensure_admin(fleet, state_dir, public_url):
    creds_path = os.path.join(state_dir, "admin.json")
    # 初期 admin は初回だけ作れる。資格情報はこの host の外に出さない
    if not os.path.exists(creds_path):
        password = secrets.token_urlsafe(24) + "A1!"
        creds = {"email": "admin@fleet.invalid", "password": password}
        fleet.call(
            "POST",
            "/api/v1/setup",
            {
                "admin": {
                    "admin": True,
                    "email": creds["email"],
                    "name": "admin",
                    "password": password,
                    "password_confirmation": password,
                },
                "org_info": {"org_name": "hikae"},
                "server_url": public_url,
            },
        )
        write_private(creds_path, json.dumps(creds))
    with open(creds_path) as f:
        creds = json.load(f)
    fleet.token = fleet.call("POST", "/api/v1/fleet/login", creds)["token"]


def ensure_enroll_secret(fleet, state_dir, export_path):
    path = os.path.join(state_dir, "enroll-secret")
    secret = read(path)
    if not secret:
        secret = secrets.token_urlsafe(32)
        write_private(path, secret)
    # Mac の登録時に管理者 (wheel) が ssh 越しに読む。読めても端末を登録できるだけ
    if read(export_path) != secret:
        write_private(export_path, secret)
    if os.geteuid() == 0:
        os.chown(export_path, 0, grp.getgrnam("wheel").gr_gid)
    os.chmod(export_path, 0o640)
    current = fleet.call("GET", "/api/v1/fleet/spec/enroll_secret")["spec"]["secrets"] or []
    if [s["secret"] for s in current] != [secret]:
        fleet.call("POST", "/api/v1/fleet/spec/enroll_secret", {"spec": {"secrets": [{"secret": secret}]}})


def ensure_script_timeout(fleet):
    config = fleet.call("GET", "/api/v1/fleet/config")
    options = config.get("agent_options") or {}
    if options.get("script_execution_timeout") != SCRIPT_TIMEOUT_S:
        options["script_execution_timeout"] = SCRIPT_TIMEOUT_S
        fleet.call("PATCH", "/api/v1/fleet/config", {"agent_options": options})
    return config


def ensure_named_policy(fleet, name, query, existing_by_name=None):
    if existing_by_name is None:
        policies = fleet.call("GET", "/api/v1/fleet/global/policies").get("policies") or []
        existing_by_name = {p["name"]: p for p in policies}
    existing = existing_by_name.get(name)
    if existing:
        if existing["query"] != query:
            fleet.call("PATCH", f"/api/v1/fleet/global/policies/{existing['id']}", {"query": query})
        return existing["id"]
    created = fleet.call(
        "POST",
        "/api/v1/fleet/global/policies",
        {"name": name, "query": query, "platform": "darwin", "description": "managed by fleet-controller"},
    )
    return created["policy"]["id"]


def ensure_policy(fleet, sha):
    return ensure_named_policy(fleet, POLICY_NAME, policy_query(sha))


def ensure_baseline_policies(fleet, sha):
    policies = fleet.call("GET", "/api/v1/fleet/global/policies").get("policies") or []
    by_name = {p["name"]: p for p in policies}
    return {
        name: ensure_named_policy(fleet, name, query, by_name)
        for name, query in baseline_policies(sha).items()
    }


def ensure_script(fleet, content):
    for script in fleet.call("GET", "/api/v1/fleet/scripts").get("scripts") or []:
        if script["name"] == SCRIPT_NAME:
            current = fleet.call("GET", f"/api/v1/fleet/scripts/{script['id']}?alt=media")
            if current == content:
                return script["id"]
            try:
                fleet.call("PATCH", f"/api/v1/fleet/scripts/{script['id']}", files={"script": (SCRIPT_NAME, content)})
                return script["id"]
            except urllib.error.HTTPError as e:
                if e.code not in (404, 405):
                    raise
            fleet.call("DELETE", f"/api/v1/fleet/scripts/{script['id']}")
            break
    return fleet.call("POST", "/api/v1/fleet/scripts", files={"script": (SCRIPT_NAME, content)})["script_id"]


def ensure_dns_profile(fleet, config, state_dir):
    doh_url = read(os.path.join(state_dir, "doh-url"))
    if not doh_url or not (config.get("mdm") or {}).get("enabled_and_configured"):
        return
    content = dns_profile(doh_url)
    profiles = fleet.call("GET", "/api/v1/fleet/configuration_profiles").get("profiles") or []
    for profile in profiles:
        if profile["name"] == DNS_PROFILE_NAME:
            current = fleet.call("GET", f"/api/v1/fleet/configuration_profiles/{profile['profile_uuid']}?alt=media")
            if current == content:
                return
            fleet.call("DELETE", f"/api/v1/fleet/configuration_profiles/{profile['profile_uuid']}")
    fleet.call("POST", "/api/v1/fleet/configuration_profiles", files={"profile": ("dns.mobileconfig", content)})


def new_activities(activities, last_id):
    """Activities newer than last_id, oldest first. last_id None means nothing exported yet."""
    fresh = [a for a in activities if isinstance(a.get("id"), int) and (last_id is None or a["id"] > last_id)]
    return sorted(fresh, key=lambda a: a["id"])


def export_activities(fleet, last_id, per_page=ACTIVITY_PAGE_SIZE):
    """Print Fleet activities newer than last_id as `fleet-activity` lines and return the newest exported id."""
    page = 0
    while True:
        resp = fleet.call(
            "GET",
            f"/api/v1/fleet/activities?order_key=id&order_direction=asc&per_page={per_page}&page={page}",
        )
        batch = resp.get("activities") or []
        for a in new_activities(batch, last_id):
            print("fleet-activity " + json.dumps(a, sort_keys=True), flush=True)
            last_id = a["id"]
        if len(batch) < per_page or not (resp.get("meta") or {}).get("has_next_results", True):
            return last_id
        page += 1


def pending_hosts(fleet, script_id, host_ids):
    pending = set()
    for hid in host_ids:
        for script in fleet.call("GET", f"/api/v1/fleet/hosts/{hid}/scripts").get("scripts") or []:
            if script.get("script_id") == script_id and (script.get("last_execution") or {}).get("status") == "pending":
                pending.add(hid)
    return pending


def main(argv):
    state_dir, api_url, public_url, template_path, export_path = argv
    state_path = os.path.join(state_dir, "controller-state.json")
    state = json.loads(read(state_path, "{}"))

    target = deploy_sha()
    if not target:
        print("deploy branch does not exist yet")
        return 0

    fleet = Fleet(api_url)
    ensure_admin(fleet, state_dir, public_url)
    # audit log を他の処理より先に外へ出し、後段の失敗で取りこぼさない
    activity_id = export_activities(fleet, state.get("activity_id"))
    write_private(state_path, json.dumps({**state, "activity_id": activity_id}))
    ensure_enroll_secret(fleet, state_dir, export_path)
    config = ensure_script_timeout(fleet)
    ensure_dns_profile(fleet, config, state_dir)
    with open(template_path) as f:
        script_id = ensure_script(fleet, render_script(f.read(), target).encode())
    policy_ids = ensure_baseline_policies(fleet, target)
    policy_platforms = baseline_policy_platforms(target)

    all_hosts = fleet.call("GET", "/api/v1/fleet/hosts").get("hosts") or []

    policy_results = {}
    for name, pid in policy_ids.items():
        p_fail = fleet.call("GET", f"/api/v1/fleet/hosts?policy_id={pid}&policy_response=failing").get("hosts") or []
        p_pass = fleet.call("GET", f"/api/v1/fleet/hosts?policy_id={pid}&policy_response=passing").get("hosts") or []
        policy_results[name] = {"passing": p_pass, "failing": p_fail}

    deploy_failing = policy_results[POLICY_NAME]["failing"]
    deploy_passing = policy_results[POLICY_NAME]["passing"]
    in_flight = pending_hosts(fleet, script_id, [h["id"] for h in deploy_failing])

    # Capture reference time after Fleet API reads so reports landing during API calls are not rejected as future.
    now = dt.datetime.now(dt.timezone.utc)
    stale_ids = stale_host_ids(all_hosts, now)
    raw_exceptions = json.loads(read(os.path.join(state_dir, "exceptions.json"), "[]"))
    active_exceptions, expired_exceptions = partition_exceptions(raw_exceptions, now.date())

    policy_stats = {}
    for name, res in policy_results.items():
        p_fail = res["failing"]
        p_pass = res["passing"]
        excepted = [h for h in p_fail if (str(h["id"]), name) in active_exceptions]
        policy_stats[name] = {
            "passing": len(p_pass),
            "failing": len(p_fail) - len(excepted),
            "excepted": len(excepted),
        }

    # 古い commit の試行回数は不要なので現在の target 分だけ残す
    attempts = {h: {target: n[target]} for h, n in state.get("attempts", {}).items() if target in n}
    excepted_deploy = {str(h["id"]) for h in deploy_failing if (str(h["id"]), POLICY_NAME) in active_exceptions}
    to_run, deploy_state = reconcile_deploy(
        deploy_failing,
        deploy_passing,
        in_flight,
        attempts,
        state.get("deploy", {}),
        target,
        now,
        all_hosts=all_hosts,
        excepted_host_ids=excepted_deploy,
        stale_host_set=stale_ids,
    )
    for hid in to_run:
        fleet.call("POST", "/api/v1/fleet/scripts/run", {"host_id": hid, "script_id": script_id})
        per_host = attempts.setdefault(str(hid), {})
        per_host[target] = per_host.get(target, 0) + 1
        print(f"apply {target[:7]} on host {hid} (attempt {per_host[target]})")

    reverification_state = reconcile_control_reverification(
        all_hosts,
        policy_results,
        state.get("reverification", {}),
        deploy_state,
        target,
        now,
        stale_host_set=stale_ids,
        policy_platforms=policy_platforms,
    )

    drift = deploy_drift(target, all_hosts, deploy_passing, deploy_failing, stale_ids)
    summary = compliance_summary(
        target,
        all_hosts,
        stale_ids,
        policy_stats,
        deploy_state,
        reverification_state,
        expired_exceptions,
        drift,
    )
    for hid in drift["mismatch"]:
        print(f"drift: host {hid} applied revision differs from verified {target[:7]}")
    print("compliance-summary " + json.dumps(summary, sort_keys=True))

    write_private(
        state_path,
        json.dumps(
            {
                "target": target,
                "attempts": attempts,
                "deploy": deploy_state,
                "reverification": reverification_state,
                "activity_id": activity_id,
            }
        ),
    )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (urllib.error.URLError, subprocess.SubprocessError) as e:
        print(f"fleet-controller: {e}", file=sys.stderr)
        sys.exit(1)
