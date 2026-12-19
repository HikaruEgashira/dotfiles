#!/usr/bin/env python3
import base64
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

spec = importlib.util.spec_from_file_location(
    "provenance_verify", Path(__file__).resolve().parents[1] / "scripts/provenance-verify.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def run(*args, cwd=None, input=None):
    subprocess.run(args, cwd=cwd, input=input, check=True, capture_output=True)


attest_spec = importlib.util.spec_from_file_location(
    "provenance_attest", Path(__file__).resolve().parents[1] / "scripts/provenance-attest.py"
)
attest = importlib.util.module_from_spec(attest_spec)
attest_spec.loader.exec_module(attest)


class ProvenanceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "repo"
        self.root.mkdir()
        self.keys = Path(tmp.name)
        for name in ("signer", "push"):
            run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(self.keys / name))
        run("git", "init", "-q", cwd=self.root)
        (self.root / "check.sh").write_text("echo ok\n")
        (self.root / "src.txt").write_text("a\n")
        (self.root / module.PROVENANCE_DIR).mkdir(parents=True)
        pub = (self.keys / "signer.pub").read_text().split()
        (self.root / module.PROVENANCE_DIR / "allowed_signers").write_text(
            f'release namespaces="{module.NAMESPACE}" {pub[0]} {pub[1]}\n'
        )
        self.commit()

    def commit(self):
        run("git", "add", "-A", cwd=self.root)
        run("git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "x", cwd=self.root)

    def attest(self, key="signer", tree=None, check_digest=None, namespace=module.NAMESPACE):
        digest = check_digest or module.file_digest(self.root, "check.sh")
        statement = {
            "_type": module.STATEMENT_TYPE,
            "predicateType": module.PREDICATE_TYPE,
            "subject": [{"name": "tree", "digest": {"sha256": tree or module.tree_digest(self.root)}}],
            "predicate": {
                "buildDefinition": {"resolvedDependencies": [{"name": "check.sh", "digest": {"sha256": digest}}]}
            },
        }
        payload = json.dumps(statement).encode()
        message = module.pae(module.PAYLOAD_TYPE, payload)
        sig = self.keys / "message.sig"
        sig.unlink(missing_ok=True)
        (self.keys / "message").write_bytes(message)
        run("ssh-keygen", "-Y", "sign", "-f", str(self.keys / key), "-n", namespace, str(self.keys / "message"))
        envelope = {
            "payloadType": module.PAYLOAD_TYPE,
            "payload": base64.b64encode(payload).decode(),
            "signatures": [{"sig": base64.b64encode(sig.read_bytes()).decode()}],
        }
        path = self.root / module.PROVENANCE_DIR / "attestation.json"
        path.write_text(json.dumps(envelope))
        self.commit()
        return path

    def check(self, path):
        module.verify(self.root, path, None)

    def test_valid(self):
        self.check(self.attest())

    def test_push_key_rejected(self):
        with self.assertRaisesRegex(module.VerifyError, "allowed_signers"):
            self.check(self.attest(key="push"))

    def test_wrong_namespace_rejected(self):
        with self.assertRaisesRegex(module.VerifyError, "allowed_signers"):
            self.check(self.attest(namespace="git"))

    def test_tree_mismatch(self):
        path = self.attest()
        (self.root / "src.txt").write_text("b\n")
        self.commit()
        with self.assertRaisesRegex(module.VerifyError, "tree digest"):
            self.check(path)

    def test_check_input_mismatch(self):
        with self.assertRaisesRegex(module.VerifyError, "check input digest"):
            self.check(self.attest(check_digest="0" * 64))

    def test_uncommitted_change_rejected(self):
        path = self.attest()
        (self.root / "src.txt").write_text("uncommitted\n")
        with self.assertRaisesRegex(module.VerifyError, "uncommitted"):
            self.check(path)

    def test_staged_change_rejected(self):
        path = self.attest()
        (self.root / "src.txt").write_text("staged\n")
        run("git", "add", "-A", cwd=self.root)
        with self.assertRaisesRegex(module.VerifyError, "uncommitted"):
            self.check(path)

    def test_check_input_read_from_commit(self):
        digest = module.file_digest(self.root, "check.sh")
        (self.root / "check.sh").write_text("echo tampered\n")
        self.assertEqual(module.file_digest(self.root, "check.sh"), digest)
        with self.assertRaisesRegex(module.VerifyError, "not a file"):
            module.file_digest(self.root, "untracked.sh")

    def owner_attest(self, key="signer"):
        for name in attest.CHECK_INPUTS:
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_text(name + "\n")
        self.commit()
        argv = sys.argv
        sys.argv = ["attest", "--root", str(self.root), "--key", str(self.keys / key), "--signers-ref", "HEAD"]
        try:
            return attest.main()
        finally:
            sys.argv = argv

    def test_owner_attest_verifies_untracked(self):
        self.assertEqual(self.owner_attest(), 0)
        path = self.root / module.PROVENANCE_DIR / "attestation.json"
        self.assertEqual(module.git(self.root, "ls-files", str(path)), b"")
        module.verify(self.root, path, "HEAD")

    def test_owner_attest_rejects_unlisted_key(self):
        self.assertEqual(self.owner_attest(key="push"), 1)

    def test_rev_pins_verified_commit(self):
        path = self.attest()
        rev = module.git(self.root, "rev-parse", "HEAD").decode().strip()
        (self.root / "src.txt").write_text("b\n")
        self.commit()
        module.verify(self.root, path, None, rev)
        with self.assertRaisesRegex(module.VerifyError, "tree digest"):
            self.check(path)

    def test_switch_builds_verified_rev(self):
        flake = (Path(module.__file__).resolve().parents[1] / "flake.nix").read_text()
        body = flake[flake.index('writeShellScriptBin "switch"') :]
        body = body[: body.index("telemetryAuditAppFor")]
        self.assertIn('flake="git+file://$root?rev=$rev"', body)
        self.assertIn('--rev "$rev"', body)
        self.assertNotIn('"$root#', body)
        self.assertEqual(body.count('"$flake#'), 5)

    def test_cli_exit_code(self):
        self.attest(key="push")
        script = Path(module.__file__)
        result = subprocess.run([sys.executable, "-I", str(script), "--root", str(self.root)], capture_output=True)
        self.assertEqual(result.returncode, 1)


if __name__ == "__main__":
    unittest.main()
