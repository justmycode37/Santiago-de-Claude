#!/bin/bash
# Extracts all 3D world shaders from the app's Swift sources and compiles them into `.metallib` packs for both
# `iphoneos` and `iphonesimulator` under `apps/ios/Santiago/Resources/Shaders/`.
# Needs the Xcode Metal toolchain (run on GitHub Actions via `gh workflow run iOS --ref <branch> -f only=shaders`
# on Macs that do not have it installed).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ios="$(cd "$here/../.." && pwd)"
dest="${1:-$ios/Santiago/Resources/Shaders}"

if ! xcrun -sdk iphoneos metal --version >/dev/null 2>&1; then
  echo "error: Metal toolchain is not installed on this Mac." >&2
  echo "Run on GitHub instead: gh workflow run iOS --ref <branch> -f only=shaders" >&2
  exit 1
fi

ios_min="$(python3 -c '
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r"deploymentTarget:\s*\n\s*iOS:\s*\"?([0-9.]+)\"?", text)
if not m: sys.exit("could not read deploymentTarget.iOS from project.yml")
print(m.group(1))
' "$ios/project.yml")"

work="$(mktemp -d "${TMPDIR:-/tmp}/santiago-shaders.XXXXXX")"
trap 'rm -rf "$work"' EXIT

"$here/extract.sh" "$work/src"

std="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["languageStandard"])' "$work/src/index.json")"
pack_min="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["minimumIOS"])' "$work/src/index.json")"
if [ "$ios_min" != "$pack_min" ]; then
  echo "error: project.yml deploymentTarget.iOS ($ios_min) != WorldShaderPack.minimumIOS ($pack_min)" >&2
  exit 1
fi

# Match `WorldShaderPack.compileOptions()` exactly (`mathMode = .fast`, `mathFloatingPointFunctions = .fast`).
# Fail loudly if the Metal compiler refuses these flags instead of silently switching flags.
math_flags=(-fmetal-math-mode=fast -fmetal-math-fp32-functions=fast)
printf '#include <metal_stdlib>\nusing namespace metal;\nkernel void _probe() {}\n' > "$work/probe.metal"
if ! xcrun -sdk iphoneos metal -c -std="$std" "${math_flags[@]}" -mios-version-min="$ios_min" "$work/probe.metal" -o "$work/probe.air"; then
  echo "error: Metal compiler refused required flags: -std=$std ${math_flags[*]} -mios-version-min=$ios_min" >&2
  exit 1
fi
echo "Metal compiler: $(xcrun -sdk iphoneos metal --version | head -1)"
echo "Options: -std=$std ${math_flags[*]} iOS>=$ios_min"

for sdk in iphoneos iphonesimulator; do
  mkdir -p "$dest/$sdk" "$work/air/$sdk"
  rm -f "$dest/$sdk"/*.metallib
  if [ "$sdk" = iphoneos ]; then
    min_flag="-mios-version-min=$ios_min"
  else
    min_flag="-mios-simulator-version-min=$ios_min"
  fi
  while IFS=$'\t' read -r name hash file; do
    air="$work/air/$sdk/$name.air"
    out="$dest/$sdk/$hash.$sdk.metallib"
    xcrun -sdk "$sdk" metal -c -std="$std" "${math_flags[@]}" "$min_flag" "$work/src/$file" -o "$air"
    xcrun -sdk "$sdk" metallib "$air" -o "$out"
    printf '  %-16s %-10s %7d B  %s\n' "$sdk" "$name" "$(wc -c < "$out")" "$(basename "$out")"
  done < <(python3 -c '
import json, sys
for s in json.load(open(sys.argv[1]))["shaders"]:
    print(s["name"], s["hash"], s["file"], sep="\t")
' "$work/src/index.json")
done

python3 -c '
import json, os, sys
index = json.load(open(sys.argv[1]))
dest = sys.argv[2]
for sdk in ("iphoneos", "iphonesimulator"):
    total = sum(os.path.getsize(os.path.join(dest, sdk, s["hash"] + "." + sdk + ".metallib")) for s in index["shaders"])
    print("Total %s: %d libraries, %d bytes (%.1f KiB)" % (sdk, len(index["shaders"]), total, total / 1024.0))
' "$work/src/index.json" "$dest"
