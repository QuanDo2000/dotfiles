#!/usr/bin/env python3
import argparse
import copy
import json
import re

from common import load_json, same_json, write_json

parser = argparse.ArgumentParser()
parser.add_argument("live")
parser.add_argument("seed")
parser.add_argument("apply", help="writable seed path, or - to leave the seed unchanged")
parser.add_argument("base")
parser.add_argument("--extension-release", help="release manifest used to render Pi settings")
args = parser.parse_args()
live_path, seed_path, base_path = args.live, args.seed, args.base
apply_path = "" if args.apply == "-" else args.apply

REDUNDANT_DEFAULTS = {
    "enableSkillCommands": True,
    "skills": ["~/.agents/skills"],
    "editorPaddingX": 0,
    "outputPad": 1,
    "transport": "auto",
}
RUNTIME_KEYS = {"lastChangelogVersion"}
RELEASE_TOKEN = "@PI_EXTENSIONS_RELEASE@"
RELEASE_PATH = "./locked-extensions/releases/"
RELEASE_ID = r"[0-9a-f]{64}"
missing = object()


def rewrite_extension_sources(config, rewrite):
    packages = config.get("packages")
    if isinstance(packages, list):
        for index, package in enumerate(packages):
            if isinstance(package, str):
                packages[index] = rewrite(package)
            elif isinstance(package, dict) and isinstance(package.get("source"), str):
                package["source"] = rewrite(package["source"])
    versions = config.get("extensionChangelogVersions")
    if isinstance(versions, dict):
        updated = {}
        for key, version in versions.items():
            try:
                package = json.loads(key)
            except ValueError:
                package = None
            if isinstance(package, dict) and isinstance(package.get("source"), str):
                source = rewrite(package["source"])
                if source != package["source"]:
                    package["source"] = source
                    key = json.dumps(package, separators=(",", ":"), ensure_ascii=False)
            updated[key] = version
        config["extensionChangelogVersions"] = updated


def extension_renderers(seed, manifest):
    release_id = load_json(manifest).get("releaseId")
    if not isinstance(release_id, str) or not re.fullmatch(RELEASE_ID, release_id):
        raise ValueError("Invalid Pi extension release ID")
    prefix = RELEASE_PATH + RELEASE_TOKEN + "/node_modules/"
    managed = set()

    def record(source):
        if source.startswith(prefix):
            managed.add(source)
        return source

    rewrite_extension_sources(seed, record)

    def collapse(source):
        # Only sources named by the reviewed seed are managed. A user's other
        # extension paths and any release IDs in unrelated settings stay intact.
        template = re.sub(r"^" + re.escape(RELEASE_PATH) + RELEASE_ID + "/",
                          RELEASE_PATH + RELEASE_TOKEN + "/", source)
        return template if template in managed else source

    def render(source):
        return source.replace(RELEASE_TOKEN, release_id) if source in managed else source

    return collapse, render


def normalize(config, keep_runtime=False):
    runtime = {}
    for key, value in REDUNDANT_DEFAULTS.items():
        if same_json(config.get(key), value):
            del config[key]
    for key in RUNTIME_KEYS:
        if keep_runtime and key in config:
            runtime[key] = config[key]
        config.pop(key, None)
    return runtime


def merge_missing(target, source):
    for key, value in source.items():
        if key not in target:
            target[key] = copy.deepcopy(value)
        elif isinstance(value, dict) and isinstance(target[key], dict):
            merge_missing(target[key], value)


def resolve(live, seed, base):
    if same_json(seed, base):
        return live
    if same_json(live, base):
        return seed
    if isinstance(live, dict) and isinstance(seed, dict) and isinstance(base, dict):
        merged = {}
        for key in sorted(live.keys() | seed.keys() | base.keys()):
            value = resolve(live.get(key, missing), seed.get(key, missing), base.get(key, missing))
            if value is not missing:
                merged[key] = value
        return merged
    return seed


try:
    live = load_json(live_path)
    live_original = copy.deepcopy(live)
except FileNotFoundError:
    if not args.extension_release:
        raise
    live, live_original = {}, None
seed = load_json(apply_path or seed_path)
seed_original = copy.deepcopy(seed)
try:
    base = load_json(base_path)
    base_original = copy.deepcopy(base)
except FileNotFoundError:
    base, base_original = {}, None

if args.extension_release:
    collapse, render = extension_renderers(load_json(seed_path), args.extension_release)
    for config in (live, seed, base):
        rewrite_extension_sources(config, collapse)

runtime = normalize(live, keep_runtime=True)
normalize(seed)
normalize(base)
if live_original is not None and base_original is not None:
    resolved = resolve(live, seed, base)
else:
    resolved = copy.deepcopy(seed)
    merge_missing(resolved, live)
    if "defaultModel" in live:
        resolved["defaultModel"] = copy.deepcopy(live["defaultModel"])

live_resolved = copy.deepcopy(resolved)
if args.extension_release:
    rewrite_extension_sources(live_resolved, render)
live_resolved.update(runtime)

baseline = resolved if apply_path else seed
if not same_json(live_resolved, live_original):
    write_json(live_path, live_resolved, prefix=".json-live-", preserve_mode=True, expected=live_original)
if apply_path and not same_json(resolved, seed_original):
    write_json(apply_path, resolved, prefix=".json-seed-", preserve_mode=True, expected=seed_original)
if not same_json(baseline, base_original):
    write_json(base_path, baseline, prefix=".json-base-", preserve_mode=True, expected=base_original)

if apply_path:
    print(f"Applied Pi config changes to tracked seed: {apply_path}")
else:
    print("Applied Pi config changes to live config; tracked seed was not writable")
