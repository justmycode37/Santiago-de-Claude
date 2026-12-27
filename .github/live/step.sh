# The rest test with hills: green, and red with nothing but the old line; the shader pack and the bridges after the join with #619.
set +e
cd "$W"; S="${TMPDIR%/}"; export QUIET=90 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
pkill -f "filter SeenTests"
ios/scripts/test-logic.sh --filter 'withHousesOnItTheMapRests' > "$OUT/$N-green.txt" 2>&1; say "rest, with it: $(grep -a 'Test run\|recorded\|error:' "$OUT/$N-green.txt" | tr '\n' ' ' | cut -c1-900)"
cp ios/Santiago/World/Ground/LandPart.swift /tmp/v/LandPart.keep
python3 - <<'PY'
p="ios/Santiago/World/Ground/LandPart.swift"; s=open(p).read(); a="        if predicting { isComing = "; assert s.count(a)==1
i=s.index(a); j=s.index("\n",i); line=s[i:j]; s=s[:i]+"        isComing = !isFull && "+line[len(a):].rstrip()[:-1].rstrip()+s[j:]; open(p,"w").write(s)
PY
git diff --stat -- ios/Santiago | tail -1
ios/scripts/test-logic.sh --filter 'withHousesOnItTheMapRests' > "$OUT/$N-red.txt" 2>&1; say "rest, only the old line: $(grep -a 'Test run\|recorded\|error:' "$OUT/$N-red.txt" | tr '\n' ' ' | cut -c1-1800)"
cp /tmp/v/LandPart.keep ios/Santiago/World/Ground/LandPart.swift
ios/scripts/test-logic.sh --filter 'WorldShaderPackTests|BridgeMouthTests|WorldRestTests|LandAroundTests|housesOnLandThatStaysCoarse|coarseLandBesideThePicture|aStopIsThereWherever' > "$OUT/$N-join.txt" 2>&1; say "after the join: $(grep -a 'Test run\|recorded\|error:' "$OUT/$N-join.txt" | tr '\n' ' ' | cut -c1-1500)"; say over
