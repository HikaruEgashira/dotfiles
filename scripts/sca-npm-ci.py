#!/usr/bin/env python3
"""Install a committed npm lockfile using only SCA-approved public tarballs."""
import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlencode

NAME = r"(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*"
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?"
HOST = "sca.gh-intel.com"
NPM = "@npmCli@"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def git(*args):
    return subprocess.check_output(["git", *args])


def archive(name, version):
    return f"/{name}/-/{name.split('/')[-1]}-{version}.tgz"


def package_name(path):
    require(path.startswith("node_modules/"), "unsupported package location")
    names = path[len("node_modules/"):].split("/node_modules/")
    require(all(re.fullmatch(NAME, part) for part in names), "unsupported package location")
    return names[-1]


def coordinates(lock):
    require(lock["lockfileVersion"] == 3, "requires lockfile v3")
    packages = []
    for path, entry in lock["packages"].items():
        if path == "":
            continue
        name = package_name(path)
        require(entry.get("name", name) == name and not entry.get("link"), "unsupported package alias or link")
        require(not entry.get("inBundle"), "bundled dependency lacks separate approval: " + path)
        version, integrity = entry.get("version", ""), entry.get("integrity", "")
        require(re.fullmatch(VERSION, version), "unsupported version")
        require(entry.get("resolved") == "https://registry.npmjs.org" + archive(name, version), "unsupported registry or alias")
        require(re.fullmatch(r"sha512-[A-Za-z0-9+/]{86}==", integrity), "requires SHA-512 integrity")
        packages.append((name, version, integrity))
    return packages


def approved(receipt, repo, lockfile, name, version, integrity):
    require(receipt["schema_version"] == 1 and receipt["repo"] == repo and
            re.fullmatch(r"[0-9a-f]{40}", receipt["head"]), "unexpected SCA receipt")
    require(any(p["lockfile"] == lockfile and p["package"] == name and
                p["new"]["version"] == version and p["new"]["integrity"] == integrity
                for p in receipt["packages"]), "no approval for exact lockfile coordinate")


def get(host, path, headers, limit):
    connection = http.client.HTTPSConnection(host, timeout=45)
    try:
        connection.request("GET", path, headers=headers)
        response = connection.getresponse()
        require(response.status == 200, f"{host} returned HTTP {response.status}")
        result = response.read(limit + 1)
        require(len(result) <= limit, "response too large")
        return result
    finally:
        connection.close()


def main():
    origin = git("remote", "get-url", "origin").decode().strip()
    match = re.fullmatch(r"(?:https://github\.com|http://127\.0\.0\.1:9300)/([\w.-]+/[\w.-]+?)(?:\.git)?", origin)
    require(match, "requires GitHub origin")
    repo = match[1]
    root = Path(git("rev-parse", "--show-toplevel").decode().strip())
    project = Path.cwd()
    require(not os.path.lexists(project / "npm-shrinkwrap.json"), "shrinkwrap overrides the approved lockfile")
    require(not os.path.lexists(project / ".npmrc"), "project-specific npm configuration unsupported")
    require(not (project / "node_modules").is_symlink(), "symlinked node_modules unsupported")
    lockfile = (project / "package-lock.json").relative_to(root).as_posix()
    for filename in ("package-lock.json", "package.json"):
        path = project / filename
        require(not path.is_symlink() and path.read_bytes() == git("show", "HEAD:" + path.relative_to(root).as_posix()), "requires committed dependency files")
    packages = coordinates(json.loads((project / "package-lock.json").read_bytes()))
    token = subprocess.check_output(["cloudflared", "access", "token", "--app", "https://" + HOST], text=True).strip()
    require(token and "\n" not in token, "Access token unavailable")
    for name, version, integrity in packages:
        query = urlencode({"name": name, "version": version, "integrity": integrity})
        body = get(HOST, f"/v1/approved-package/{repo}?{query}", {"Cookie": "CF_Authorization=" + token}, 2**20)
        approved(json.loads(body), repo, lockfile, name, version, integrity)
    with tempfile.TemporaryDirectory() as directory:
        cache = Path(directory) / "cache"
        env = {k: v for k, v in os.environ.items() if not k.lower().startswith("npm_config_")}
        npm = [NPM, "--userconfig", os.devnull, "--globalconfig", str(cache / "empty.npmrc"), "--offline", "--ignore-scripts", "--no-audit", "--no-fund", "--cache", str(cache)]
        for name, version, integrity in packages:
            data = get("registry.npmjs.org", archive(name, version), {}, 64 * 2**20)
            require(hashlib.sha512(data).digest() == base64.b64decode(integrity[7:], validate=True), "tarball digest mismatch")
            tarball = Path(directory) / "package.tgz"
            tarball.write_bytes(data)
            subprocess.run([*npm, "cache", "add", str(tarball)], check=True, cwd=directory, env=env)
        subprocess.run([*npm, "ci"], check=True, env=env)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
