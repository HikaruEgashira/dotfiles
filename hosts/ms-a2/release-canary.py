"""Local release marker canary. Only the service writes its generation history."""

import argparse
import json
import os
import re
import socket
import socketserver
import sqlite3
import subprocess
import sys
from pathlib import Path

SOCKET = Path(os.environ.get("RUNTIME_DIRECTORY", "/run/hikaevi-release-canary")) / "control"


def probe(generation):
    directory = Path(os.environ.get("CANARY_GENERATIONS", Path(__file__).with_name("canary-generations")))
    result = subprocess.run(
        [sys.executable, "-I", str(directory / (generation + ".py"))],
        capture_output=True, text=True, timeout=2, check=True,
    )
    if result.stdout.strip() != generation:
        raise ValueError("unexpected probe response")
    return generation


def apply(db, action, candidate):
    with db:
        current, previous = db.execute("SELECT current, previous FROM release").fetchone()
        if action == "deploy":
            if not isinstance(candidate, str) or not re.fullmatch(r"[A-Za-z0-9._-]{1,128}", candidate):
                raise ValueError("invalid generation")
            if candidate != current:
                db.execute("UPDATE release SET current=?, previous=?", (candidate, current))
        elif action == "rollback":
            if previous is None:
                raise ValueError("no previous generation")
            db.execute("UPDATE release SET current=?, previous=NULL", (previous,))
        elif action != "health":
            raise ValueError("unknown action")
        return probe(db.execute("SELECT current FROM release").fetchone()[0])


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            self.connection.settimeout(3)
            action, candidate = json.loads(self.rfile.readline(512))
            result = {"healthy": apply(self.server.db, action, candidate)}
        except (ValueError, TypeError, TimeoutError, subprocess.SubprocessError) as error:
            result = {"error": str(error)}
        self.wfile.write(json.dumps(result).encode() + b"\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("deploy").add_argument("generation")
    for action in ("health", "rollback", "serve"):
        commands.add_parser(action)
    args = parser.parse_args()
    if args.action == "serve":
        os.umask(0o077)
        state = Path(os.environ["STATE_DIRECTORY"])
        with sqlite3.connect(state / "generations.sqlite") as db:
            db.execute("CREATE TABLE IF NOT EXISTS release (current TEXT NOT NULL, previous TEXT)")
            db.execute("INSERT INTO release SELECT 'baseline', NULL WHERE NOT EXISTS (SELECT 1 FROM release)")
            db.commit()
            SOCKET.unlink(missing_ok=True)
            with socketserver.UnixStreamServer(str(SOCKET), Handler) as server:
                server.db = db
                server.serve_forever()
    else:
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(5)
            client.connect(str(SOCKET))
            client.sendall(json.dumps([args.action, getattr(args, "generation", None)]).encode() + b"\n")
            response = json.loads(client.makefile("rb").readline(1024))
            if "error" in response:
                parser.exit(1, response["error"] + "\n")
            print(response["healthy"])


if __name__ == "__main__":
    main()
