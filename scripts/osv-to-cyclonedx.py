#!/usr/bin/env python3
import argparse
import json
import sys


def components(entries):
    for entry in entries:
        for affected in entry.get("affected", []):
            package = affected.get("package", {})
            purl = package.get("purl")
            name = package.get("name") or (purl.split("/")[-1].split("@")[0] if purl else entry["id"])
            for version in affected.get("versions") or [""]:
                component = {"type": "application", "name": name, "version": version}
                if purl:
                    component["purl"] = purl
                yield component


def convert(*documents):
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "version": 1,
        "components": [c for entries in documents for c in components(entries)],
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("inputs", nargs="+")
    args = parser.parse_args()
    documents = []
    for path in args.inputs:
        with open(path) as handle:
            documents.append(json.load(handle))
    json.dump(convert(*documents), sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
