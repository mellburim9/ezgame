#!/usr/bin/env python3
"""Manage remote EZGame licenses using the owner's Wrangler login."""
import argparse
import hashlib
from pathlib import Path
import re
import secrets
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("action", choices=("add", "remove", "list"))
parser.add_argument("label", nargs="?")
args = parser.parse_args()
if args.action != "list" and not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", args.label or ""):
    parser.error("supply a tester label using letters, numbers, underscores or hyphens")
if args.action == "add":
    key = secrets.token_hex(24)
    digest = hashlib.sha256(key.encode()).hexdigest()
    sql = f"INSERT INTO licenses(label,digest) VALUES ('{args.label}','{digest}');"
elif args.action == "remove":
    sql = f"DELETE FROM licenses WHERE label='{args.label}';"
else:
    sql = "SELECT label, CASE WHEN mac IS NULL THEN 'available' ELSE 'bound' END AS status FROM licenses ORDER BY label;"
# Send only the digest to Cloudflare. Temporary SQL files also keep it out of shell history.
with tempfile.NamedTemporaryFile("w", suffix=".sql") as f:
    f.write(sql)
    f.flush()
    command = ["--command", sql] if args.action == "list" else ["--file", f.name, "--yes"]
    subprocess.run(["npx", "wrangler@4", "d1", "execute", "ezgame-access", "--remote", *command],
                   cwd=Path(__file__).resolve().parent, check=True)
if args.action == "add":
    print("Access key (shown once):", key)
