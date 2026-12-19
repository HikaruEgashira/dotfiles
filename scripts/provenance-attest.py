#!/usr/bin/env python3
"""switch 前に、検証済みの commit を owner の SSH 鍵で署名した来歴にする。

署名は ssh-agent (Secretive なら Touch ID) で行い、秘密鍵はこの script に渡さない。
出力は作業木の .github/provenance/attestation.json (git 管理外) で、
scripts/provenance-verify.py が origin/main の allowed_signers で検証する。
"""
import argparse
import base64
import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("provenance_verify", Path(__file__).with_name("provenance-verify.py"))
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)

# 来歴が対象 commit の build と検証の入力を固定していることを示す
CHECK_INPUTS = ("flake.nix", "flake.lock", "scripts/provenance-verify.py")


def statement(root: Path, rev: str) -> dict:
    commit = verify.git(root, "rev-parse", "--verify", f"{rev}^{{commit}}").decode().strip()
    return {
        "_type": verify.STATEMENT_TYPE,
        "predicateType": verify.PREDICATE_TYPE,
        "subject": [{"name": verify.TREE_SUBJECT, "digest": {"sha256": verify.tree_digest(root, commit)}}],
        "predicate": {
            "buildDefinition": {
                "buildType": "https://github.com/HikaruEgashira/dotfiles/switch@v1",
                "externalParameters": {"rev": commit},
                "resolvedDependencies": [
                    {"name": name, "digest": {"sha256": verify.file_digest(root, name, commit)}} for name in CHECK_INPUTS
                ],
            },
            "runDetails": {"builder": {"id": "owner-attest"}},
        },
    }


def sign(payload: bytes, key: Path) -> bytes:
    with tempfile.TemporaryDirectory() as tmp:
        message = Path(tmp) / "message"
        message.write_bytes(verify.pae(verify.PAYLOAD_TYPE, payload))
        # 公開鍵を渡すと ssh-keygen は ssh-agent に署名を頼む
        subprocess.run(["ssh-keygen", "-Y", "sign", "-f", str(key), "-n", verify.NAMESPACE, str(message)], check=True)
        return (Path(tmp) / "message.sig").read_bytes()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=".")
    parser.add_argument("--rev", default="HEAD")
    parser.add_argument("--key", required=True, help="署名に使う公開鍵 (.pub)。秘密鍵は ssh-agent 側に置く")
    parser.add_argument("--signers-ref", default="origin/main")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    try:
        verify.require_clean(root)
        payload = json.dumps(statement(root, args.rev), sort_keys=True).encode()
        envelope = {
            "payloadType": verify.PAYLOAD_TYPE,
            "payload": base64.b64encode(payload).decode(),
            "signatures": [{"sig": base64.b64encode(sign(payload, Path(args.key))).decode()}],
        }
        out = root / verify.PROVENANCE_DIR / "attestation.json"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(envelope, indent=2) + "\n")
        verify.verify(root, out, args.signers_ref, args.rev)
    except (verify.VerifyError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"provenance-attest: {error}", file=sys.stderr)
        return 1
    print(f"provenance-attest: {out} verified for {args.rev}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
