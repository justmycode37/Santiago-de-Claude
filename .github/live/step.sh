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
# what the land's build waits for, five times with nothing in Metal's caches
ios/scripts/test-logic.sh --filter BuildTimesTests > "$OUT/$N-build.txt" 2>&1; w=$(path ios); grep -a "^BUILD\|error:" "$w/test.log" | sort -u | head > /tmp/v/build.lines
for i in 1 2 3 4; do rm -rf "$(getconf DARWIN_USER_CACHE_DIR)"*/com.apple.metal* "$(getconf DARWIN_USER_CACHE_DIR)"com.apple.metal*; (cd "$w" && SANTIAGO_RESOURCES="$W/ios/Santiago/Resources/Data" swift test --skip-build --filter BuildTimesTests 2>&1 | grep -a "^BUILD" >> /tmp/v/build.lines); done
say "$(cat /tmp/v/build.lines | tr '\n' ' ')"; rm ios/SantiagoTests/BuildTimesTests.swift
mkdir -p /tmp/v/clean; rm -rf /tmp/v/clean/ios; cp -R ios /tmp/v/clean/ios
log() { grep -a "Test run\|recorded\|error:\|^BESIDE\|^TIGHT" "$1" | sort -u | tr '\n' ' ' | cut -c1-1500; }
raw() { echo "$S/santiago-logic-$(cd "$1" && pwd | shasum | cut -c1-8)/test.log"; }
# the flat map's leap, over and over: a copy of the tests' file writes down what it sees
leaps() { # name tree
  python3 .github/live/leap.py "/tmp/v/$1/ios/SantiagoTests/FlatSightTests.swift"
  (cd /tmp/v/$1 && ios/scripts/test-logic.sh --filter aLeapIsNotBareForLong > /tmp/v/$1.first 2>&1); local w; w=$(path /tmp/v/$1/ios); cp "$w/test.log" /tmp/v/$1.leaps
  for i in 1 2 3 4 5 6 7 8 9; do (cd "$w" && SANTIAGO_RESOURCES=/tmp/v/$1/ios/Santiago/Resources/Data swift test --skip-build --filter aLeapIsNotBareForLong >> /tmp/v/$1.leaps 2>&1); done
  grep -a "LEAP\|recorded\|error:\|NOT TESTED" /tmp/v/$1.leaps > "$OUT/$N-leap-$1.txt"; say "leap, $1: $(grep -ac 'LEAP good' /tmp/v/$1.leaps) good, $(grep -ac 'LEAP BAD' /tmp/v/$1.leaps) bad"
}
(
  # as #614 is and as native-ios-dev is
  rm -rf /tmp/v/flat; mkdir -p /tmp/v/flat; for i in 1 2 3 4 5 6; do git fetch -q --depth 1 origin "$(cat .github/live/base)" && break; sleep 3; done; git archive "$(cat .github/live/base)" ios | tar -x -C /tmp/v/flat; leaps flat
  rm -rf /tmp/v/leap; mkdir -p /tmp/v/leap; cp -R /tmp/v/clean/ios /tmp/v/leap/ios; leaps leap
) & flat=$!
ios/scripts/test-logic.sh --filter 'GroundPagesTests|FlatSightTests|TrafficTests|StationTests|LandTests|LandAroundTests|WorldLoadTests|WorldRestTests' > "$OUT/$N-green.txt" 2>&1; say "with the cures: $(log "$OUT/$N-green.txt") $(log "$(raw ios)")"
(
  A=ios/Santiago/World/Model/LandAround.swift; P=ios/Santiago/World/Stations/StationPart.swift; new='theLandDoesNotWaitForWhatCompresses|onAQuickNetworkTheOwnGround|whatWasAskedForBesideThePictureStays|theLandOfAStopIsGoneThroughOnce|whereTwoStationsHaveATrack'
  cp .github/live/LandAround.old $A; sed -i '' 's/else { early\[i\] = land.news; continue }/else { continue }/; s/isSeen ? off(r.place) : 0/0/' $P; sed -i '' '/if turn != .ground, isQuick() { turn = .ground }/d' ios/Santiago/World/Model/WorldEntry.swift
  sed -i '' 's/^        pipeline = try await landPipeline$/        await encoding?.value; pipeline = try await landPipeline/' ios/Santiago/World/Ground/LandPart.swift
  ios/scripts/test-logic.sh --filter "$new" > "$OUT/$N-red.txt" 2>&1; say "as it was: $(log "$OUT/$N-red.txt")"
  # a store that is full, as it was; and a station by its own middle always, as in version 15
  cp /tmp/v/clean/$P $P; cp /tmp/v/clean/ios/Santiago/World/Model/WorldEntry.swift ios/Santiago/World/Model/WorldEntry.swift; cp /tmp/v/clean/ios/Santiago/World/Ground/LandPart.swift ios/Santiago/World/Ground/LandPart.swift; sed -i '' 's/isSeen ? off(r.place) : 0/off(r.place)/' $P
  cp /tmp/v/TightTests.keep ios/SantiagoTests/TightTests.swift; ios/scripts/test-logic.sh --filter 'TightTests|whereTwoStationsHaveATrack' > "$OUT/$N-tight.txt" 2>&1; say "full, dc44d2e74, and a station by its middle: $(log "$(raw ios)")"
  cp /tmp/v/clean/$A $A; cp /tmp/v/clean/$P $P; ios/scripts/test-logic.sh --filter TightTests > "$OUT/$N-tight.txt" 2>&1; say "full, cured: $(log "$(raw ios)")"
) & tests=$!
wait $flat
# the app itself: what knows the map is in no logic test; with the port for a slow line put in, for whoever measures
rm -rf /tmp/v/app; mkdir -p /tmp/v/app; cp -R /tmp/v/clean/ios /tmp/v/app/ios; python3 .github/live/slow-net.py /tmp/v/app
(cd /tmp/v/app && xcodebuild -project ios/Santiago.xcodeproj -scheme Santiago -derivedDataPath /tmp/v/dd -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=YES build > /tmp/v/app.txt 2>&1); say "the app: $(grep -E 'error:|BUILD (SUCCEEDED|FAILED)' /tmp/v/app.txt | sort -u | head -8 | tr '\n' ' ' | cut -c1-1500)"; rm -rf /tmp/v/dd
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
