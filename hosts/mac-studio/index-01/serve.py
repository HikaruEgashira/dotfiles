"""Manage only the Mac Studio Index 01 HTTPS mount. No changes without add/remove."""

import argparse
from contextlib import closing, contextmanager
from copy import deepcopy
import errno
import fcntl
from hashlib import sha256
from http.client import HTTPConnection, HTTPException, HTTPSConnection
import json
import os
import re
import socket
import ssl
import stat
import subprocess
import sys
import time
import uuid


SOCKET = "/var/run/tailscaled.socket"
CLI = ("/run/current-system/sw/bin/tailscale", f"--socket={SOCKET}")
API_PATH = "/localapi/v0/serve-config"
MOUNT = "/index-01"
TARGET = "http://127.0.0.1:18401"
T3 = "http://127.0.0.1:3773"
UNSIGNED = b"Check Sign requests, signing secret and phone clock.\n"
FUNNEL = b"Funnel not accepted. Use the VPN.\n"


class Refuse(Exception):
    pass


@contextmanager
def diagnose(stage):
    try:
        yield
    except (OSError, HTTPException) as error:
        number = getattr(error, "errno", None)
        if isinstance(error, socket.gaierror):
            detail = "DNS lookup"
        elif isinstance(error, ssl.SSLCertVerificationError):
            detail = "TLS certificate verification"
            code = getattr(error, "verify_code", None)
            if type(code) is int:
                detail += f" (verify_code={code})"
        elif isinstance(error, ssl.SSLError):
            detail = "TLS"
        elif isinstance(error, TimeoutError):
            detail = "timeout"
        elif isinstance(error, HTTPException):
            detail = "HTTP protocol"
        else:
            detail = errno.errorcode.get(number, "socket or file I/O") if type(number) is int else "I/O"
        if type(number) is int:
            detail += f" (errno={number})"
        raise Refuse(f"{stage} failed during {detail}.") from None


def status():
    try:
        raw = subprocess.run(
            [*CLI, "status", "--peers=false", "--json"], stdin=subprocess.DEVNULL, capture_output=True,
            timeout=15, check=True,
        ).stdout
    except (OSError, subprocess.SubprocessError):
        raise Refuse("Could not query Tailscale status.") from None
    return decode(raw)


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise Refuse("Ambiguous Tailscale JSON.")
    return result


def decode(raw):
    try:
        result = json.loads(raw, object_pairs_hook=unique)
    except (ValueError, RecursionError):
        raise Refuse("Invalid Tailscale JSON.") from None
    if not isinstance(result, dict):
        raise Refuse("Missing Tailscale state.")
    return result


class LocalAPI(HTTPConnection):
    def connect(self):
        info = os.lstat(SOCKET)
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid != 0:
            raise Refuse("Expected the system tailscaled Unix socket.")
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(SOCKET)


def request(method, body=None, etag=None):
    if method not in ("GET", "POST"):
        raise Refuse("Unsupported LocalAPI operation.")
    headers = {"Connection": "close", "Tailscale-Cap": "152", "Accept": "application/json"}
    if method == "POST":
        if not isinstance(etag, str) or not re.fullmatch("[0-9a-f]{64}", etag) or not body:
            raise Refuse("Missing a valid Serve precondition.")
        headers.update({"Content-Type": "application/json", "If-Match": etag})
    with diagnose(f"Tailscale LocalAPI {method}"), closing(LocalAPI("local-tailscaled.sock", timeout=10)) as conn:
        conn.request(method, API_PATH, body, headers)
        with conn.getresponse() as response:
            if response.status == 412:
                raise Refuse("Serve configuration changed. Conditional update refused (412).")
            if response.status != 200:
                raise Refuse(f"Tailscale LocalAPI {method} failed (HTTP {response.status}).")
            if method == "POST":
                if response.read(1):
                    raise Refuse("Unexpected LocalAPI response. Check Serve status.")
                return
            raw = response.read(1024 * 1024 + 1)
            if (response.headers.get_content_type() != "application/json"
                    or len(raw) > 1024 * 1024 or response.length):
                raise Refuse("Unexpected LocalAPI configuration response.")
            # v1.106.5 hashes exactly the JSON bytes it returns, without ETag quotes.
            tag = sha256(raw).hexdigest()
            if response.headers.get_all("ETag") != [tag]:
                raise Refuse("Missing, ambiguous or mismatched Serve ETag.")
            return decode(raw), tag


def snapshot():
    state = status()
    node = state.get("Self")
    if (state.get("BackendState") != "Running" or not isinstance(node, dict)
            or node.get("Online") is not True or str(node.get("HostName")).lower() != "mac-studio"):
        raise Refuse("Expected Mac Studio online on Tailscale.")
    host = str(node.get("DNSName")).removesuffix(".")
    if not re.fullmatch(r"mac-studio(?:-[0-9]+)?\.[a-z0-9-]+\.ts\.net", host):
        raise Refuse("Unexpected Mac Studio MagicDNS name.")
    cfg, tag = request("GET")
    if (cfg.keys() - {"TCP", "Web", "Services", "Foreground", "AllowFunnel"}
            or not isinstance(cfg.get("Services", {}), dict)):
        raise Refuse("Unrecognized Serve configuration.")
    # Empty maps are omitted. Serve can clear a Funnel setting for the entire port.
    if cfg.get("Foreground", {}) != {} or cfg.get("AllowFunnel", {}) != {}:
        raise Refuse("Foreground or Funnel configuration present or unclear.")
    tcp, web = cfg.get("TCP"), cfg.get("Web")
    hp = f"{host}:443"
    if (not isinstance(tcp, dict) or tcp.get("443") != {"HTTPS": True}
            or tcp["443"]["HTTPS"] is not True or not isinstance(web, dict)
            or [key for key in web if key.endswith(":443")] != [hp]
            or not isinstance(web[hp], dict) or web[hp].keys() != {"Handlers"}):
        raise Refuse("Expected the existing HTTPS listener on port 443.")
    handlers = web[hp]["Handlers"]
    if not isinstance(handlers, dict) or handlers.get("/") not in ({"Proxy": T3}, {"Proxy": T3 + "/"}):
        raise Refuse("Unexpected T3 Code root handler.")
    for path, handler in handlers.items():
        if (not path.startswith("/") or "//" in path or any(s in (".", "..") for s in path.split("/"))
                or not isinstance(handler, dict) or path.startswith(MOUNT + "/")
                or (path == MOUNT and handler != {"Proxy": TARGET})
                or (path != MOUNT and handler.get("Proxy") in (TARGET, TARGET + "/"))):
            raise Refuse("Conflicting or ambiguous Serve handler.")
    return host, cfg, tag


def probe(host=None):
    now = int(time.time())
    headers = {
        "Content-Type": "multipart/form-data; boundary=probe",
        "X-Index-Webhook-Version": "1", "X-Index-Timestamp": str(now),
        "X-Index-Trigger": "test-event", "X-Index-Test": "true",
        "X-Index-Delivery": str(uuid.uuid4()),
    }
    fields = {"transcription": "Index webhook test event", "test": "true",
              "recordedAt": str(now * 1000), "client": "ring"}
    body = "".join(f'--probe\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'
                   for k, v in fields.items()) + "--probe--\r\n"
    def check(connection, path, extra, code, message, stage):
        with diagnose(stage), closing(connection) as conn:
            conn.request("POST", path, body.encode("ascii"), headers | extra)
            with conn.getresponse() as response:
                if (response.status != code or response.read(len(message) + 1) != message
                        or response.length):
                    raise Refuse(f"{stage} returned an unexpected response (HTTP {response.status}).")

    check(HTTPConnection("127.0.0.1", 18401, timeout=4), "/", {}, 401, UNSIGNED, "Local bridge signature check")
    check(HTTPConnection("127.0.0.1", 18401, timeout=4), "/", {"Tailscale-Funnel-Request": "?1"},
          403, FUNNEL, "Local bridge Funnel check")
    if host:
        # http.client does not follow redirects. Only the unsigned test goes over HTTPS.
        with diagnose("Serve HTTPS client setup"):
            connection = HTTPSConnection(host, 443, timeout=10, context=ssl.create_default_context())
        check(connection, MOUNT, {}, 401, UNSIGNED, "Serve HTTPS self-check")


def manage(action):
    if sys.platform != "darwin":
        raise Refuse("Mac Studio only.")
    host, before, tag = snapshot()
    expected = deepcopy(before)
    handlers = expected["Web"][f"{host}:443"]["Handlers"]
    present = MOUNT in handlers
    if action in ("check", "verify") and not present:
        raise Refuse("Index 01 mount is absent.")
    if action != "remove":
        probe(host if action == "verify" else None)
    if action == "add" and not present:
        handlers[MOUNT] = {"Proxy": TARGET}
    elif action == "remove" and present:
        del handlers[MOUNT]
    if snapshot() != (host, before, tag):
        raise Refuse("Serve state changed before update. No change made.")
    if expected != before:
        body = json.dumps(expected, separators=(",", ":"), allow_nan=False).encode()
        request("POST", body, tag)
        if snapshot()[:2] != (host, expected):
            raise Refuse("Unexpected Serve state after update. Inspect before retrying.")
    if action == "verify":
        return f"https://{host}{MOUNT} verified (unsigned test rejected with HTTP 401)"
    return f"https://{host}{MOUNT} " + ("configured" if MOUNT in handlers else "absent")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "verify", "add", "remove"))
    args = parser.parse_args()
    try:
        with open(__file__, "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            print(manage(args.action))
    except Refuse as error:
        sys.exit(str(error))
    except (OSError, HTTPException):
        sys.exit("Local operation failed. Check Tailscale and the bridge before retrying.")


if __name__ == "__main__":
    main()
