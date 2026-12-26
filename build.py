"""Emit the exact Solidity Standard JSON input, with no network or package manager."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parent
lock = json.loads((root / "build.lock.json").read_text(encoding="utf-8"))
sources = {}
for key, spec in lock["sources"].items():
    path = (root / spec["path"]).resolve()
    path.relative_to(root)
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != spec["sha256"]:
        raise ValueError("Source mismatch: " + key)
    sources[key] = {"content": data.decode("utf-8")}
print(json.dumps({"language": "Solidity", "sources": sources, "settings": lock["settings"]}))
