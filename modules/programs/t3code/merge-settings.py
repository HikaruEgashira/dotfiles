#!/usr/bin/env python3
"""Safely merge managed ACP provider instances into T3 Code settings.json."""

import copy
import json
import os
import stat
import sys
import tempfile


def read_json_nofollow(path: str) -> tuple[dict | None, bool]:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except FileNotFoundError:
        return {}, False
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():
            raise RuntimeError(f"Unsafe settings file: {path}")
        raw = os.read(fd, st.st_size + 1)
        if not raw.strip():
            return {}, True
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            print(f"t3codeProviders: {path} must be a JSON object; left untouched", file=sys.stderr)
            return None, True
        return data, True
    except json.JSONDecodeError:
        print(f"t3codeProviders: {path} is not valid JSON; left untouched", file=sys.stderr)
        return None, True
    finally:
        os.close(fd)


def atomic_write(path: str, content: str) -> None:
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".settings.json.", dir=parent)
    try:
        os.fchmod(fd, 0o600)
        os.write(fd, content.encode("utf-8"))
        os.fsync(fd)
        os.close(fd)
        fd = -1
        os.replace(tmp_path, path)
    finally:
        if fd >= 0:
            os.close(fd)
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)


def merge_environment(existing: object, managed_vars: list[dict]) -> list[dict]:
    managed_by_name = {entry["name"]: entry for entry in managed_vars}
    merged: list[dict] = []
    seen: set[str] = set()
    if isinstance(existing, list):
        for entry in existing:
            if isinstance(entry, dict) and isinstance(entry.get("name"), str):
                name = entry["name"]
                if name in seen:
                    continue
                seen.add(name)
                if name in managed_by_name:
                    merged.append(dict(managed_by_name[name]))
                else:
                    merged.append(copy.deepcopy(entry))
    for entry in managed_vars:
        if entry["name"] not in seen:
            merged.append(dict(entry))
            seen.add(entry["name"])
    return merged


def merge_settings(settings: dict, payload: dict) -> dict:
    out = copy.deepcopy(settings)
    instances = out.get("providerInstances")
    if not isinstance(instances, dict):
        instances = {}
        out["providerInstances"] = instances

    instance_id = payload["instanceId"]
    existing = instances.get(instance_id)
    entry = copy.deepcopy(existing) if isinstance(existing, dict) else {}

    entry["driver"] = "acpRegistry"
    entry.setdefault("displayName", payload["displayName"])
    entry.setdefault("enabled", True)
    entry.setdefault("usageAccess", "allowed")

    cfg = entry.get("config")
    cfg = copy.deepcopy(cfg) if isinstance(cfg, dict) else {}
    cfg["source"] = "local"
    cfg["commandPath"] = payload["commandPath"]
    cfg["commandArgs"] = list(payload["commandArgs"])
    entry["config"] = cfg

    managed_env = payload.get("environment") or []
    if managed_env:
        entry["environment"] = merge_environment(entry.get("environment"), managed_env)

    instances[instance_id] = entry
    return out


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: merge-settings.py <settings.json> <payload-json>", file=sys.stderr)
        return 2
    path = sys.argv[1]
    payload = json.loads(sys.argv[2])
    current, existed = read_json_nofollow(path)
    if current is None:
        return 0
    updated = merge_settings(current, payload)
    if existed and updated == current:
        return 0
    atomic_write(path, json.dumps(updated, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
