#!/bin/bash
# Release check: verifies every current 3D world shader library is present in the bundled `.metallib` packs for both
# `iphoneos` and `iphonesimulator`, and that no stale `.metallib` files remain. Needs no Metal toolchain.
# Usage: ios/scripts/shaders/check.sh [shaders-dir]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ios="$(cd "$here/../.." && pwd)"
dest="${1:-$ios/Santiago/Resources/Shaders}"

work="$(mktemp -d "${TMPDIR:-/tmp}/santiago-shaders-check.XXXXXX")"
trap 'rm -rf "$work"' EXIT

"$here/extract.sh" "$work/src"

python3 -c '
import json, os, sys
index = json.load(open(sys.argv[1]))
dest = sys.argv[2]
expected = {s["hash"]: s["name"] for s in index["shaders"]}
missing = []
stale = []
corrupt = []

for sdk in ("iphoneos", "iphonesimulator"):
    d = os.path.join(dest, sdk)
    want_files = {f"{h}.{sdk}.metallib": name for h, name in expected.items()}
    have_files = set(os.listdir(d)) if os.path.isdir(d) else set()
    for fname, name in sorted(want_files.items(), key=lambda kv: kv[1]):
        path = os.path.join(d, fname)
        if fname not in have_files:
            missing.append((sdk, name, fname))
        else:
            with open(path, "rb") as f:
                magic = f.read(4)
            if magic != b"MTLB":
                corrupt.append((sdk, name, fname))
    for fname in sorted(have_files):
        if fname.endswith(".metallib") and fname not in want_files:
            stale.append((sdk, fname))

for sdk, name, fname in missing:
    print(f"MISSING [{sdk}]: {name} ({fname})")
for sdk, name, fname in corrupt:
    print(f"CORRUPT [{sdk}]: {name} ({fname}, bad magic)")
for sdk, fname in stale:
    print(f"STALE   [{sdk}]: {fname}")

if missing or corrupt or stale:
    print(f"\nShader pack out of date: {len(missing)} missing, {len(corrupt)} corrupt, {len(stale)} stale.")
    print("Rebuild on GitHub: gh workflow run iOS --ref <branch> -f only=shaders")
    print("Download:          gh run download <run-id> -n shaders -D ios/Santiago/Resources/Shaders")
    sys.exit(1)

print(f"OK: {len(expected)}/{len(expected)} shader libraries ready for iphoneos and iphonesimulator (0 stale).")
' "$work/src/index.json" "$dest"
