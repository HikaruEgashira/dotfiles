import base64
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("installer", Path(__file__).resolve().parents[1] / "scripts/sca-npm-ci.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)
installer.NPM = "npm"


class Replay(unittest.TestCase):
    def test_nested_paths(self):
        self.assertEqual(installer.package_name("node_modules/@org/parent/node_modules/@other/child"), "@other/child")
        for path in ("file/test", "node_modules/foo/node_modules/../bar", "node_modules/foo//node_modules/bar",
                     "node_modules/foo/node_modules/", "node_modules/foo/child", "node_modules/@scope/../name"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                installer.package_name(path)

    def test_exact_approval_offline_install_and_denials(self):
        package = {"name": "example", "version": "1.0.0"}
        raw = json.dumps(package).encode()
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w:gz") as tar:
            info = tarfile.TarInfo("package/package.json")
            info.size = len(raw)
            tar.addfile(info, io.BytesIO(raw))
        artifact = buffer.getvalue()
        digest = "sha512-" + base64.b64encode(hashlib.sha512(artifact).digest()).decode()
        entry = dict(package, integrity=digest, resolved="https://registry.npmjs.org/example/-/example-1.0.0.tgz")
        root = {"name": "fixture", "version": "1.0.0", "dependencies": {"example": "1.0.0"}}
        lock = dict(root, lockfileVersion=3, packages={"": root, "node_modules/example": entry})
        receipt = {"schema_version": 1, "repo": "org/repo", "head": "1" * 40,
                   "packages": [{"lockfile": "package-lock.json", "package": "example", "new": entry}]}
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, {"HOME": temp}):
            previous = Path.cwd()
            try:
                os.chdir(temp)
                Path("package.json").write_text(json.dumps(root))
                Path("package-lock.json").write_text(json.dumps(lock))
                def git(*args):
                    if "origin" in args:
                        return b"https://github.com/org/repo.git"
                    if "--show-toplevel" in args:
                        return str(Path.cwd()).encode()
                    return Path(args[1].removeprefix("HEAD:")).read_bytes()
                with patch.object(installer, "git", git), patch.object(subprocess, "check_output", return_value="fixture"):
                    with patch.object(installer, "get", side_effect=[json.dumps(receipt).encode(), artifact]):
                        installer.main()
                    self.assertEqual(json.loads(Path("node_modules/example/package.json").read_bytes()), package)
                    with patch.object(installer, "get", side_effect=[json.dumps(receipt).encode(), b"tampered"]):
                        with self.assertRaisesRegex(ValueError, "digest mismatch"):
                            installer.main()
                    receipt["packages"] = []
                    with patch.object(installer, "get", return_value=json.dumps(receipt).encode()) as request:
                        with self.assertRaisesRegex(ValueError, "no approval"):
                            installer.main()
                        self.assertEqual(request.call_count, 1)
            finally:
                os.chdir(previous)


if __name__ == "__main__":
    unittest.main()
