#!/usr/bin/env python3
"""Safely merge managed oMLX provider settings into ~/.areal/config.toml."""

import copy
import json
import os
import re
import stat
import sys
import tempfile
import tomllib

BARE_KEY_RE = re.compile(r"^[A-Za-z0-9_-]+$")


def format_key(key: str) -> str:
    return key if BARE_KEY_RE.match(key) else json.dumps(key)


def format_value(val) -> str:
    if isinstance(val, bool):
        return "true" if val else "false"
    if isinstance(val, int):
        return str(val)
    if isinstance(val, float):
        return repr(val)
    if isinstance(val, str):
        return json.dumps(val)
    if isinstance(val, list):
        return "[" + ", ".join(format_value(item) for item in val) + "]"
    if isinstance(val, dict):
        items = ", ".join(f"{format_key(k)} = {format_value(v)}" for k, v in val.items())
        return "{ " + items + " }" if items else "{}"
    raise TypeError(f"Unsupported TOML value type: {type(val).__name__}")


def dump_toml(doc: dict) -> str:
    lines: list[str] = []

    def emit_table(table: dict, prefix: list[str]) -> None:
        scalars = []
        subtables = []
        for k, v in table.items():
            if isinstance(v, dict):
                subtables.append((k, v))
            else:
                scalars.append((k, v))
        if prefix and (scalars or not subtables):
            if lines:
                lines.append("")
            lines.append("[" + ".".join(format_key(p) for p in prefix) + "]")
        for k, v in scalars:
            lines.append(f"{format_key(k)} = {format_value(v)}")
        for k, v in subtables:
            emit_table(v, [*prefix, k])

    emit_table(doc, [])
    return "\n".join(lines) + "\n"


def read_toml_nofollow(path: str) -> tuple[dict, bool]:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except FileNotFoundError:
        return {}, False
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():
            raise RuntimeError(f"Unsafe target file: {path}")
        raw = os.read(fd, st.st_size + 1)
        if not raw.strip():
            return {}, True
        return tomllib.loads(raw.decode("utf-8")), True
    finally:
        os.close(fd)


def atomic_write(path: str, content: str) -> None:
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".config.toml.", dir=parent)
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


def merge_config(doc: dict, payload: dict) -> dict:
    out = copy.deepcopy(doc)
    out.setdefault("schema_version", 2)

    model = out.get("model")
    if not isinstance(model, dict):
        model = {}
        out["model"] = model

    if not model.get("provider"):
        model["provider"] = "omlx"
        model["name"] = payload["model"]
        model.setdefault("context_window_tokens", payload["contextWindow"])
        model.setdefault("max_output_tokens", payload["maxOutputTokens"])

    providers = model.get("providers")
    if not isinstance(providers, dict):
        providers = {}
        model["providers"] = providers

    capabilities = {
        "tools": True,
        "vision": False,
        "reasoning": payload["reasoning"],
        "reasoning_effort_options": ["low", "medium", "high"] if payload["reasoning"] else [],
    }
    providers["omlx"] = {
        "name": "oMLX",
        "protocol": "chat-completions",
        "endpoint": payload["endpoint"],
        "enabled": True,
        "models": [
            {
                "id": payload["model"],
                "display_name": payload["displayName"],
                "enabled": True,
                "capabilities": capabilities,
            }
        ],
    }
    return out


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: merge-config.py <config.toml> <payload-json>", file=sys.stderr)
        return 2
    path = sys.argv[1]
    payload = json.loads(sys.argv[2])
    current, existed = read_toml_nofollow(path)
    updated = merge_config(current, payload)
    if existed and updated == current:
        return 0
    atomic_write(path, dump_toml(updated))
    return 0


if __name__ == "__main__":
    sys.exit(main())
