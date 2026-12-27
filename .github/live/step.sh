# The two tests changed last: green, and the tilt's red where nothing is asked for beside the picture.
set +e
cd "$W"; S="${TMPDIR%/}"; export QUIET=90 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
gzip -c /tmp/v/here.txt > "$OUT/$N-here.gz"; gzip -c /tmp/v/v15.txt > "$OUT/$N-v15.gz"
ios/scripts/test-logic.sh --filter 'coarseLandBesideThePicture|housesOnLandThatStaysCoarse' > "$OUT/$N-green.txt" 2>&1; say "with it: $(grep -a 'Test run' "$OUT/$N-green.txt" | tr '\n' ' ')"
sed -i '' 's/^            let beside = isFull ? \[\] : around.wishes/            let beside = true ? [] : around.wishes/' ios/Santiago/World/Ground/LandPart.swift; grep -c 'beside = true' ios/Santiago/World/Ground/LandPart.swift
ios/scripts/test-logic.sh --filter 'coarseLandBesideThePicture' > "$OUT/$N-red.txt" 2>&1; say "without it: $(grep -a 'Test run\|may tilt\|error:' "$OUT/$N-red.txt" | tr '\n' ' ' | cut -c1-900)"; say over
