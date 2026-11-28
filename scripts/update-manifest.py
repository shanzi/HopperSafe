#!/usr/bin/env python3
"""Refresh sha256 hashes in checks/manifest.json and bump "version" when any script changed.

Run after editing a check script, before committing:
    python3 scripts/update-manifest.py          # update in place
    python3 scripts/update-manifest.py --check  # exit 1 if the manifest is stale (for CI/build)
"""
import hashlib
import json
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent / "checks"
path = root / "manifest.json"
manifest = json.loads(path.read_text())

changed = []
for check in manifest["checks"]:
    data = (root / check["script"]).read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if check.get("sha256") != digest:
        changed.append(check["id"])
        check["sha256"] = digest

if "--check" in sys.argv:
    if changed:
        print("manifest.json is stale for: " + ", ".join(changed) + " (run scripts/update-manifest.py)")
        sys.exit(1)
    sys.exit(0)

if changed:
    manifest["version"] = int(manifest.get("version", 0)) + 1
    path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    print(f"Updated {', '.join(changed)}; manifest version {manifest['version']}")
else:
    print(f"No script changes; manifest version {manifest['version']}")
