#!/usr/bin/env python3
"""Refresh sha256 hashes in checks/manifest.json and bump "version" when anything changed.

The version is bumped when a script's hash changed, or when the manifest differs from the one in
the last commit (names, descriptions, weights, ...) while still carrying that commit's version.

Run after editing a check script, before committing:
    python3 scripts/update-manifest.py          # update in place
    python3 scripts/update-manifest.py --check  # exit 1 if the manifest is stale (for CI/build)
"""
import hashlib
import json
import pathlib
import subprocess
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

bl = manifest.get("blocklist")
if bl:
    digest = hashlib.sha256((root / bl["file"]).read_bytes()).hexdigest()
    if bl.get("sha256") != digest:
        changed.append("blocklist")
        bl["sha256"] = digest

def committed_manifest():
    try:
        out = subprocess.run(["git", "show", "HEAD:checks/manifest.json"], cwd=root,
                             capture_output=True, text=True, check=True).stdout
        return json.loads(out)
    except Exception:
        return None

def without_version(m):
    return {k: v for k, v in m.items() if k != "version"}

head = committed_manifest()
edited = (head is not None and without_version(head) != without_version(manifest)
          and int(manifest.get("version", 0)) <= int(head.get("version", 0)))

if "--check" in sys.argv:
    if changed or edited:
        print("manifest.json is stale (" + (", ".join(changed) or "edited without a version bump")
              + "); run scripts/update-manifest.py")
        sys.exit(1)
    sys.exit(0)

if changed or edited:
    base = max(int(manifest.get("version", 0)), int((head or {}).get("version", 0)))
    manifest["version"] = base + 1
    path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    print(f"Updated {', '.join(changed) or 'manifest fields'}; manifest version {manifest['version']}")
else:
    print(f"No script changes; manifest version {manifest['version']}")
