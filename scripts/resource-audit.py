#!/usr/bin/env python3
import argparse
from collections import deque
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


HISTORY_LIMIT = 7 * 24 * 4
REMINDER_SECONDS = 6 * 3600
PRESSURE = {"1": "normal", "2": "warning", "4": "critical"}


def output(*command):
    try:
        result = subprocess.run(
            command, capture_output=True, check=True, timeout=10,
            env={**os.environ, "LC_ALL": "C"},
        )
    except (OSError, subprocess.SubprocessError):
        return None
    # osascript は通知センターへの接続失敗でも終了コード 0 を返す。
    if command[0] == "osascript" and b"connection to notification center invalid" in result.stderr.lower():
        return None
    return result.stdout.decode(errors="replace").strip()


def disk_space():
    report = output("df", "-Pk", str(Path.home()))
    if not report:
        return None
    # APFS 上で Used + Available は共有コンテナの総容量と一致しない。
    row = re.fullmatch(r".+?\s+(\d+)\s+\d+\s+(\d+)\s+\d+%\s+.+", report.splitlines()[-1])
    if not row:
        return None
    total, available = map(int, row.groups())
    if total == 0 or available > total:
        return None
    return {
        "total_kib": total,
        "available_kib": available,
        "free_pct": (available * 10000 // total) / 100,
    }


def top_rss_names():
    rows = output("ps", "-axo", "rss=,ucomm=")
    ranked = []
    for line in (rows or "").splitlines():
        match = re.fullmatch(r"\s*(\d+)\s+([\w.()+ -]{1,64})", line)
        if match:
            ranked.append((int(match[1]), match[2].strip()))
    return [name for _, name in sorted(ranked, reverse=True)[:5]] or None


def snapshot():
    level = output("sysctl", "-n", "kern.memorystatus_vm_pressure_level") or ""
    pressure = PRESSURE.get(level, "unknown")
    report = output("memory_pressure", "-Q") or ""
    total = re.search(r"^The system has (\d+) \(", report, re.M)
    free = re.search(r"^System-wide memory free percentage: (\d{1,3})%$", report, re.M)
    sample = {
        "time": int(time.time()),
        "pressure": pressure,
        "pressure_level": int(level) if re.fullmatch(r"[0-9]{1,10}", level) else None,
        "memory_total_bytes": int(total[1]) if total else None,
        "memory_free_pct": int(free[1]) if free and int(free[1]) <= 100 else None,
        "disk": disk_space(),
    }
    if pressure in ("warning", "critical"):
        sample["top_rss_names"] = top_rss_names()
    return sample


def alerts(sample):
    messages = {}
    pressure = sample["pressure"]
    if pressure == "unknown":
        messages["pressure-unknown"] = "圧力を取得できません。アクティビティモニタの「メモリ」を確認。"
    elif pressure != "normal":
        messages[pressure] = f"メモリ圧力 {pressure}。アクティビティモニタでメモリ順にアプリを確認。"
    disk = sample["disk"]
    if disk is None:
        messages["disk-unknown"] = '容量を取得できません。ターミナルで df -Pk "$HOME" を確認。'
    elif disk["free_pct"] < 10:
        messages["disk-low"] = f"ディスク空き {disk['free_pct']}%。回収状況は ~/.cache/disk-maintenance.log を確認。"
    return messages


def record(directory):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    history = directory / "history.jsonl"
    with (directory / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        sample = snapshot()
        rows = deque(maxlen=HISTORY_LIMIT)
        if history.exists():
            with history.open() as stream:
                rows.extend(stream)
        previous = json.loads(rows[-1]) if rows else {}
        recent = {
            reason: when for reason, when in previous.get("last_notified", {}).items()
            if 0 <= sample["time"] - when < REMINDER_SECONDS
        }
        messages = {reason: msg for reason, msg in alerts(sample).items() if reason not in recent}
        if messages:
            script = 'on run argv\ndisplay notification (item 1 of argv) with title "Mac resource audit"\nend run'
            sent = output("osascript", "-e", script, " ".join(messages.values()))
            sample["notification_failed" if sent is None else "notified"] = list(messages)
            if sent is not None:
                recent.update(dict.fromkeys(messages, sample["time"]))
        if recent:
            sample["last_notified"] = recent
        rows.append(json.dumps(sample) + "\n")
        pending = directory / "history.new"
        with pending.open("w") as stream:
            stream.writelines(rows)
        pending.replace(history)


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="print one snapshot without writing or notifying")
    mode.add_argument("--disk-sample", action="store_true", help="print available MiB and whole free percent for disk-maintenance")
    args = parser.parse_args()
    if args.disk_sample:
        disk = disk_space()
        if disk is None:
            sys.exit("disk-maintenance: HOME の空き容量を取得できません")
        print(disk["available_kib"] // 1024, int(disk["free_pct"]))
    elif args.dry_run:
        print(json.dumps(snapshot()))
    else:
        os.umask(0o077)
        state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
        record(state / "resource-audit")


if __name__ == "__main__":
    main()
