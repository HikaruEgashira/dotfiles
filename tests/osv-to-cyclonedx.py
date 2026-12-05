import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("converter", ROOT / "scripts/osv-to-cyclonedx.py")
converter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(converter)
FIXTURES = ROOT / "tests/fixtures/osv"


class ConvertTest(unittest.TestCase):
    def test_every_entry_becomes_a_component(self):
        documents = [json.loads((FIXTURES / name).read_text()) for name in ("managed.json", "drift.json")]
        bom = converter.convert(*documents)
        self.assertEqual(bom["bomFormat"], "CycloneDX")
        self.assertTrue(bom["specVersion"])
        found = {(c["name"], c["version"], c.get("purl")) for c in bom["components"]}
        expected = {
            (a["package"]["purl"].split("/")[-1], v, a["package"]["purl"])
            for entries in documents for e in entries for a in e["affected"] for v in a["versions"]
        }
        self.assertTrue(expected)
        self.assertEqual(found, expected)
        self.assertEqual(len(bom["components"]), sum(len(e["affected"]) for d in documents for e in d))


if __name__ == "__main__":
    unittest.main()
