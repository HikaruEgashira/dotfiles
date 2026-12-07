#!/usr/bin/env python3
"""署名済み来歴 (DSSE で包んだ in-toto Statement v1 / SLSA provenance v1) を検証し、失敗なら非 0 で終わる。"""
import argparse
import base64
import hashlib
import json
import subprocess
import sys
import tempfile
from pathlib import Path

PAYLOAD_TYPE = "application/vnd.in-toto+json"
STATEMENT_TYPE = "https://in-toto.io/Statement/v1"
PREDICATE_TYPE = "https://slsa.dev/provenance/v1"
NAMESPACE = "hikaevi-provenance"
PROVENANCE_DIR = ".github/provenance"
TREE_SUBJECT = "tree"


class VerifyError(Exception):
    pass


def pae(payload_type: str, payload: bytes) -> bytes:
    head = f"DSSEv1 {len(payload_type.encode())} {payload_type} {len(payload)} ".encode()
    return head + payload


def git(root: Path, *args: str) -> bytes:
    result = subprocess.run(["git", "-C", str(root), *args], capture_output=True)
    if result.returncode != 0:
        raise VerifyError(f"git {' '.join(args)}: {result.stderr.decode().strip()}")
    return result.stdout


def tree_digest(root: Path, rev: str = "HEAD") -> str:
    """来歴自身は木に含まれて循環するので、.github/provenance を除いた ls-tree を hash する。"""
    entries = git(root, "ls-tree", "-r", "-z", rev).split(b"\0")
    kept = [e for e in entries if e and not e.split(b"\t", 1)[1].startswith(f"{PROVENANCE_DIR}/".encode())]
    return hashlib.sha256(b"\0".join(kept)).hexdigest()


def file_digest(root: Path, name: str, rev: str = "HEAD") -> str:
    result = subprocess.run(["git", "-C", str(root), "cat-file", "blob", f"{rev}:{name}"], capture_output=True)
    if not name or result.returncode != 0:
        raise VerifyError(f"check input {name!r} is not a file inside the repository")
    return hashlib.sha256(result.stdout).hexdigest()


def require_clean(root: Path) -> None:
    """switch は検証した commit を build するので、追跡ファイルの未 commit 変更は検証対象とずれる。"""
    if git(root, "status", "--porcelain", "--untracked-files=no").strip():
        raise VerifyError("worktree has uncommitted changes to tracked files")


def verify_signature(envelope: dict, signers: Path, workdir: Path) -> None:
    signatures = envelope.get("signatures")
    if not isinstance(signatures, list) or not signatures:
        raise VerifyError("envelope has no signatures")
    payload = base64.b64decode(envelope["payload"], validate=True)
    message = pae(envelope["payloadType"], payload)
    principals = []
    for line in signers.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            principals.extend(line.split()[0].split(","))
    for index, entry in enumerate(signatures):
        sig = workdir / f"sig{index}"
        sig.write_bytes(base64.b64decode(entry["sig"], validate=True))
        for principal in principals:
            result = subprocess.run(
                ["ssh-keygen", "-Y", "verify", "-f", str(signers), "-I", principal, "-n", NAMESPACE, "-s", str(sig)],
                input=message,
                capture_output=True,
            )
            if result.returncode == 0:
                return
    raise VerifyError("no signature verifies against allowed_signers")


def verify(root: Path, attestation: Path, signers_ref: str | None, rev: str = "HEAD") -> None:
    require_clean(root)
    envelope = json.loads(attestation.read_text())
    if envelope.get("payloadType") != PAYLOAD_TYPE:
        raise VerifyError(f"payloadType must be {PAYLOAD_TYPE}")
    with tempfile.TemporaryDirectory() as tmp:
        workdir = Path(tmp)
        signers = workdir / "allowed_signers"
        if signers_ref:
            signers.write_bytes(git(root, "show", f"{signers_ref}:{PROVENANCE_DIR}/allowed_signers"))
        else:
            signers.write_bytes((root / PROVENANCE_DIR / "allowed_signers").read_bytes())
        verify_signature(envelope, signers, workdir)
    statement = json.loads(base64.b64decode(envelope["payload"], validate=True))
    if statement.get("_type") != STATEMENT_TYPE or statement.get("predicateType") != PREDICATE_TYPE:
        raise VerifyError("statement is not in-toto v1 with SLSA provenance v1")
    subjects = {s.get("name"): s.get("digest", {}) for s in statement.get("subject", [])}
    if subjects.get(TREE_SUBJECT, {}).get("sha256") != tree_digest(root, rev):
        raise VerifyError("tree digest mismatch")
    deps = statement.get("predicate", {}).get("buildDefinition", {}).get("resolvedDependencies", [])
    if not deps:
        raise VerifyError("no check inputs recorded")
    for dep in deps:
        name = dep.get("name", "")
        if dep.get("digest", {}).get("sha256") != file_digest(root, name, rev):
            raise VerifyError(f"check input digest mismatch: {name}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=".")
    parser.add_argument("--attestation")
    parser.add_argument("--signers-ref", help="read allowed_signers from this git ref (last verified main)")
    parser.add_argument("--rev", default="HEAD", help="commit whose tree the attestation must cover")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    attestation = Path(args.attestation) if args.attestation else root / PROVENANCE_DIR / "attestation.json"
    try:
        verify(root, attestation, args.signers_ref, args.rev)
    except (VerifyError, OSError, ValueError, KeyError) as error:
        print(f"provenance: verification failed: {error}", file=sys.stderr)
        return 1
    print("provenance: verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
