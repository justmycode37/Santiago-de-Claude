# The count of the joined head with rest in every view, against version 14's list and against native-ios-dev as it is.
set +e
cd "$W"; S="${TMPDIR%/}"; export QUIET=90 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
path() { echo "$S/santiago-logic-$(cd "$1" && pwd | shasum | cut -c1-8)"; }
get() { rm -rf "/tmp/v/$1"; mkdir -p "/tmp/v/$1"; if [ "$2" = here ]; then cp -R ios "/tmp/v/$1/ios"; else for i in 1 2 3 4 5 6; do git fetch -q --depth 1 origin "$2" && break; sleep 3; done; git archive "$2" ios | tar -x -C "/tmp/v/$1"; fi; }
few() { (cd "/tmp/v/$1/ios/SantiagoTests" && ls *.swift | grep -vE '^(WorldPicture|RepoFiles|SeenTests)\.swift$' | xargs rm); cp ios/SantiagoTests/SeenTests.swift "/tmp/v/$1/ios/SantiagoTests/"
  # (the compiler falls over this class's own deinit when it optimises)
  sed -i '' 's/^    @ObservationIgnored private var refusals = 0$/&\
    nonisolated deinit {}/' "$(find "/tmp/v/$1/ios/Santiago" -name WhenUnlocked.swift)"; }
quick() { local w; w=$(path /tmp/v/$1/ios); echo "$w" > /tmp/v/$1.path
  (cd /tmp/v/$1 && sed 's/^log="\$work\/test.log".*/exit 0/' ios/scripts/test-logic.sh > ios/scripts/only-folder.sh && bash ios/scripts/only-folder.sh > /dev/null 2>&1)
  (cd "$w" && swift build --build-tests -Xswiftc -O > /tmp/v/$1.build 2>&1); say "$1: $(tail -1 /tmp/v/$1.build | cut -c1-200)"; grep -aE "error:" /tmp/v/$1.build | sort -u | head -12 | cut -c1-300
}
count() { # name quick
  (cd "$(cat /tmp/v/$1.path)" && export SEEN_MOST=10000 SANTIAGO_RESOURCES=/tmp/v/$1/ios/Santiago/Resources/Data SANTIAGO_LANDMARKS=/tmp/v/$1/ios/Santiago/Resources/Landmarks SEEN=/tmp/v/$1.txt SEEN_TILES=/tmp/tiles; [ -z "$2" ] || export SEEN_QUICK=1; swift test --skip-build -Xswiftc -O --filter SeenTests > /tmp/v/$1.run 2>&1; say "$1 ended, $?: $(grep -aE 'Test run|recorded|error' /tmp/v/$1.run | tr '\n' ' ' | cut -c1-500)") &
}
show() {
  [ -f /tmp/v/here.txt ] || return
  python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/here.txt nospan > "$OUT/$N-mine.txt" 2>&1; gzip -c /tmp/v/here.txt > "$OUT/$N-here.gz"
  [ -f /tmp/v/base.txt ] || return
  python3 .github/live/compare.py /tmp/v/base.txt /tmp/v/here.txt > "$OUT/$N-base.txt" 2>&1; gzip -c /tmp/v/base.txt > "$OUT/$N-base.gz"
}
mkdir -p /tmp/v /tmp/tiles; gunzip -c "$OUT/7-v14.gz" > /tmp/v/v14.txt; rm -f /tmp/v/here.txt /tmp/v/base.txt; say "version 14: $(grep -c '^view' /tmp/v/v14.txt) views"
(while sleep 60; do show; done) & shower=$!
mv ios/SantiagoTests/SeenTests.swift /tmp/v/SeenTests.keep; mv ios/SantiagoTests/TightTests.swift /tmp/v/TightTests.keep
mkdir -p /tmp/v/clean; rm -rf /tmp/v/clean/ios; cp -R ios /tmp/v/clean/ios
log() { grep -a "Test run\|recorded\|error:\|^BESIDE\|^TIGHT" "$1" | sort -u | tr '\n' ' ' | cut -c1-1500; }
raw() { echo "$S/santiago-logic-$(cd "$1" && pwd | shasum | cut -c1-8)/test.log"; }
(
  new='whatWasAskedForBesideThePictureStays|theLandOfAStopIsGoneThroughOnce'
  ios/scripts/test-logic.sh --filter "$new|LandAroundTests|WorldRestTests|aStopIsThereWherever|housesOnLandThatStaysCoarse|coarseLandBesideThePicture" > "$OUT/$N-green.txt" 2>&1; say "with the cures: $(log "$OUT/$N-green.txt") $(log "$(raw ios)")"
  cp .github/live/LandAround.old ios/Santiago/World/Model/LandAround.swift; sed -i '' 's/else { early\[i\] = land.news; continue }/else { continue }/' ios/Santiago/World/Stations/StationPart.swift
  ios/scripts/test-logic.sh --filter "$new" > "$OUT/$N-red.txt" 2>&1; say "as it was: $(log "$OUT/$N-red.txt")"
  # a store that is full, as it was
  cp /tmp/v/TightTests.keep ios/SantiagoTests/TightTests.swift; ios/scripts/test-logic.sh --filter TightTests > "$OUT/$N-tight.txt" 2>&1; say "full, dc44d2e74: $(log "$(raw ios)")"
  cp /tmp/v/clean/ios/Santiago/World/Model/LandAround.swift ios/Santiago/World/Model/LandAround.swift; ios/scripts/test-logic.sh --filter TightTests > "$OUT/$N-tight.txt" 2>&1; say "full, cured: $(log "$(raw ios)")"
) & tests=$!
get() { rm -rf "/tmp/v/$1"; mkdir -p "/tmp/v/$1"; if [ "$2" = here ]; then cp -R /tmp/v/clean/ios "/tmp/v/$1/ios"; else for i in 1 2 3 4 5 6; do git fetch -q --depth 1 origin "$2" && break; sleep 3; done; git archive "$2" ios | tar -x -C "/tmp/v/$1"; fi; }
few() { (cd "/tmp/v/$1/ios/SantiagoTests" && ls *.swift | grep -vE '^(WorldPicture|RepoFiles|SeenTests)\.swift$' | xargs rm); cp /tmp/v/SeenTests.keep "/tmp/v/$1/ios/SantiagoTests/SeenTests.swift"
  sed -i '' 's/^    @ObservationIgnored private var refusals = 0$/&\
    nonisolated deinit {}/' "$(find "/tmp/v/$1/ios/Santiago" -name WhenUnlocked.swift)"; }
get here here; few here; quick here; count here
get base "$(cat .github/live/base)"; few base; quick base; count base quick
wait $tests
get tight "$(cat .github/live/base)"; cp /tmp/v/TightTests.keep /tmp/v/tight/ios/SantiagoTests/TightTests.swift; (cd /tmp/v/tight && ios/scripts/test-logic.sh --filter TightTests > "$OUT/$N-tight.txt" 2>&1); say "full, native-ios-dev: $(log "$(raw /tmp/v/tight/ios)")"
# the join with #618, beside the count
get join "$(cat .github/live/join)"; (cd /tmp/v/join && ios/scripts/test-logic.sh --filter 'Tunnel|LandCut|LandTests|LandSheet|BridgeTests|BridgeMouthTests|WorldShaderPackTests|WorldRestTests|LandAroundTests' > "$OUT/$N-join.txt" 2>&1; say "with 618: $(grep -a 'Test run\|recorded\|error:' "$OUT/$N-join.txt" | tr '\n' ' ' | cut -c1-1800)")
while pgrep -qf "filter SeenTests"; do sleep 10; done
kill $shower; show; say over
