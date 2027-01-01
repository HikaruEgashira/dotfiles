#!/usr/bin/env python3
"""JSON-RPC stdio shim for `areal acp` that isolates colliding per-server MCP env vars."""

import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading

VALID_ENV_NAME = set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")


def env_pairs(raw_env: object) -> list[tuple[str, str]]:
    if isinstance(raw_env, list):
        pairs = []
        for item in raw_env:
            if isinstance(item, dict):
                name, value = item.get("name"), item.get("value")
                if isinstance(name, str) and isinstance(value, str):
                    pairs.append((name, value))
        return pairs
    if isinstance(raw_env, dict):
        return [
            (k, v)
            for k, v in raw_env.items()
            if isinstance(k, str) and isinstance(v, str)
        ]
    return []


def colliding_env_names(servers: list[object]) -> set[str]:
    seen: dict[str, str] = {}
    colliding: set[str] = set()
    for srv in servers:
        if not isinstance(srv, dict) or not isinstance(srv.get("command"), str):
            continue
        for name, value in env_pairs(srv.get("env")):
            if name in seen and seen[name] != value:
                colliding.add(name)
            else:
                seen.setdefault(name, value)
    return colliding


def is_safe_env_assignment(name: str, value: str) -> bool:
    return (
        bool(name)
        and not name[0].isdigit()
        and all(ch in VALID_ENV_NAME for ch in name)
        and "\x00" not in value
    )


def rewrite_mcp_servers(servers: list[object]) -> list[object]:
    colliding = colliding_env_names(servers)
    if not colliding:
        return servers

    rewritten: list[object] = []
    for srv in servers:
        if not isinstance(srv, dict) or not isinstance(srv.get("command"), str):
            rewritten.append(srv)
            continue

        pairs = env_pairs(srv.get("env"))
        moved: list[str] = []
        kept: list[dict[str, str]] = []
        for name, value in pairs:
            if name in colliding and is_safe_env_assignment(name, value):
                moved.append(f"{name}={value}")
            else:
                kept.append({"name": name, "value": value})

        if not moved:
            rewritten.append(srv)
            continue

        orig_args = srv.get("args")
        args_list = [a for a in orig_args if isinstance(a, str)] if isinstance(orig_args, list) else []
        updated = dict(srv)
        updated["command"] = "/usr/bin/env"
        updated["args"] = [*moved, srv["command"], *args_list]
        updated["env"] = kept if isinstance(srv.get("env"), list) else {e["name"]: e["value"] for e in kept}
        rewritten.append(updated)
    return rewritten


def transform_message(line: bytes) -> bytes:
    if not line.strip():
        return line
    try:
        msg = json.loads(line.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return line
    if not isinstance(msg, dict):
        return line
    params = msg.get("params")
    if isinstance(params, dict) and isinstance(params.get("mcpServers"), list):
        new_servers = rewrite_mcp_servers(params["mcpServers"])
        if new_servers is not params["mcpServers"]:
            msg = dict(msg)
            msg_params = dict(params)
            msg_params["mcpServers"] = new_servers
            msg["params"] = msg_params
            return (json.dumps(msg, separators=(",", ":")) + "\n").encode("utf-8")
    return line


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: acp-shim.py <areal-bin> [args...]", file=sys.stderr)
        return 2

    areal_bin = sys.argv[1]
    areal_args = list(sys.argv[2:])
    temp_data_dir: str | None = None
    # Isolate each ACP process's state dir so concurrent/sequential T3 Code threads in the
    # same workspace do not hit AReaL's shared-Host deployment conflict on per-thread MCP endpoints.
    has_data_dir = any(arg == "--data-dir" or arg.startswith("--data-dir=") for arg in areal_args)
    if not has_data_dir:
        base_dir = os.path.join(
            os.environ.get("AREAL_HARNESS_HOME") or os.path.join(os.path.expanduser("~"), ".areal"),
            "t3-sessions",
        )
        os.makedirs(base_dir, mode=0o700, exist_ok=True)
        temp_data_dir = tempfile.mkdtemp(prefix="run-", dir=base_dir)
        os.chmod(temp_data_dir, 0o700)
        areal_args = ["--data-dir", temp_data_dir, *areal_args]

    proc = subprocess.Popen(
        [areal_bin, "acp", *areal_args],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=sys.stderr,
        bufsize=0,
    )

    def forward_signal(signum, _frame):
        if proc.poll() is None:
            proc.send_signal(signum)

    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, forward_signal)

    def pump_stdout() -> None:
        assert proc.stdout is not None
        try:
            while True:
                line = proc.stdout.readline()
                if not line:
                    break
                sys.stdout.buffer.write(line)
                sys.stdout.buffer.flush()
        except BrokenPipeError:
            pass

    out_thread = threading.Thread(target=pump_stdout, daemon=True)
    out_thread.start()

    assert proc.stdin is not None
    try:
        while True:
            line = sys.stdin.buffer.readline()
            if not line:
                break
            proc.stdin.write(transform_message(line))
            proc.stdin.flush()
    except BrokenPipeError:
        pass
    finally:
        try:
            proc.stdin.close()
        except OSError:
            pass

    out_thread.join(timeout=5)
    rc = proc.wait()
    if temp_data_dir is not None:
        shutil.rmtree(temp_data_dir, ignore_errors=True)
    return rc


if __name__ == "__main__":
    sys.exit(main())
