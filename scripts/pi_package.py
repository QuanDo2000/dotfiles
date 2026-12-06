#!/usr/bin/env python3
"""Shared preparation and lock validation for the pinned Pi npm package."""

import argparse
import json
from pathlib import Path
import sys


PACKAGE_NAME = "@earendil-works/pi-coding-agent"


def read_object(path, **options):
    value = json.loads(path.read_text(encoding="utf-8"), **options)
    if not isinstance(value, dict):
        raise ValueError(f"{path.name} must contain a JSON object")
    return value


def strip_dev_dependencies(path):
    manifest = read_object(path)
    if "devDependencies" in manifest:
        del manifest["devDependencies"]
        # Serialize before opening the file for writing.
        encoded = json.dumps(manifest, ensure_ascii=True, allow_nan=False, separators=(",", ":"))
        path.write_text(encoded + "\n", encoding="utf-8")


def check_lock(path, version):
    lock = read_object(path)
    packages = lock.get("packages")
    root = packages.get("") if isinstance(packages, dict) else None
    for entry in (lock, root):
        if not isinstance(entry, dict) or entry.get("name") != PACKAGE_NAME or entry.get("version") != version:
            raise ValueError(f"{path.name} does not match {PACKAGE_NAME}@{version}")


def lock_without_integrity(value):
    if isinstance(value, dict):
        return {key: lock_without_integrity(item) for key, item in value.items() if key != "integrity"}
    if isinstance(value, list):
        return [lock_without_integrity(item) for item in value]
    if isinstance(value, float) and value == 0:
        return 0.0  # JSON numbers do not distinguish positive and negative zero.
    return value


def compare_locks(embedded, reviewed):
    def reject_constant(token):
        raise ValueError(f"invalid JSON constant {token}")

    def canonical(path):
        lock = read_object(path, parse_int=float, parse_float=float, parse_constant=reject_constant)
        # Compare JSON, not Python values (where True equals 1).
        return json.dumps(lock_without_integrity(lock), sort_keys=True, allow_nan=False)

    if canonical(embedded) != canonical(reviewed):
        raise ValueError("embedded npm shrinkwrap differs from the reviewed lock")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    strip = commands.add_parser("strip-dev-dependencies")
    strip.add_argument("manifest", type=Path)
    check = commands.add_parser("check-lock")
    check.add_argument("lock", type=Path)
    check.add_argument("version")
    compare = commands.add_parser("compare-locks")
    compare.add_argument("embedded", type=Path)
    compare.add_argument("reviewed", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "strip-dev-dependencies":
            strip_dev_dependencies(args.manifest)
        elif args.command == "check-lock":
            check_lock(args.lock, args.version)
        else:
            compare_locks(args.embedded, args.reviewed)
    except (OSError, ValueError) as error:
        print(f"Pi package: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
