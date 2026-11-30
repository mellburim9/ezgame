#!/usr/bin/env python3
"""Manage a JSON access registry. Run locally or over SSH on its host."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import secrets
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("registry", type=Path)
parser.add_argument("action", choices=["add", "remove", "list"])
parser.add_argument("name", nargs="?")
args = parser.parse_args()
if args.action != "list" and not args.name:
    parser.error("supply a unique tester alias")
path = args.registry
with open(str(path) + ".lock", "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    entries = json.loads(path.read_text()) if path.exists() else {}
    if args.action == "list":
        print("\n".join(sorted(entries)))
        raise SystemExit
    if args.action == "add":
        if args.name in entries:
            parser.error("alias already exists")
        token = secrets.token_hex(24)
        entries[args.name] = hashlib.sha256(token.encode()).hexdigest()
    else:
        if args.name not in entries:
            parser.error("unknown alias")
        del entries[args.name]
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as tmp:
        json.dump(entries, tmp)
    os.chmod(tmp.name, 0o644)
    os.replace(tmp.name, path)
    if args.action == "add":
        print(token)
