# The new tests again; then the count: what each view shows with version 14, with #614 cured and with it as it was (7ddc06421), each opened anew. And the two tests that have to be red on that.
set +e
cd "$W"; S="${TMPDIR%/}"; export QUIET=90 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
path() { echo "$S/santiago-logic-$(cd "$1" && pwd | shasum | cut -c1-8)"; }
build() { # name ios-folder filter
  (cd "$2/.." && env -u SEEN ios/scripts/test-logic.sh --filter "$3" > "$OUT/$N-build-$1.txt" 2>&1); path "$2" > /tmp/v/$1.path; cp "$(path "$2")/test.log" /tmp/v/$1.log
  say "$1: $(grep -a 'Build complete' /tmp/v/$1.log | head -1) $(grep -a 'Test run with' /tmp/v/$1.log | tr '\n' ' ')"; grep -aE "error:|recorded an issue|^BESIDE" /tmp/v/$1.log | sort -u | head -25 | cut -c1-420
}
count() { # name ios-folder
  (cd "$(cat /tmp/v/$1.path)" && SANTIAGO_RESOURCES=$2/Santiago/Resources/Data SANTIAGO_LANDMARKS=$2/Santiago/Resources/Landmarks SEEN=/tmp/v/$1.txt SEEN_TILES=/tmp/tiles swift test --skip-build --filter SeenTests > /tmp/v/$1.run 2>&1; say "$1 ended, $?: $(grep -aE 'Test run|recorded|error' /tmp/v/$1.run | tr '\n' ' ' | cut -c1-500)") &
}
show() {
  python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/mine.txt > "$OUT/$N-mine.txt" 2>&1
  [ -f /tmp/v/was.txt ] && python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/was.txt > "$OUT/$N-was.txt" 2>&1
  for v in v14 mine was; do [ -f /tmp/v/$v.txt ] && gzip -c /tmp/v/$v.txt > "$OUT/$N-$v.gz"; done
}
rm -rf /tmp/v; mkdir -p /tmp/v /tmp/tiles
build mine "$W/ios" "(LandAroundTests|SeenTests)"
for c in v14:e4bee2d943506bd9aff2c33e197505dddfaff3bb was:7ddc06421ad0dd9ad581255611b12e441eda24e0; do mkdir -p /tmp/v/${c%%:*}; git fetch -q --depth 1 origin ${c##*:}; git archive ${c##*:} ios | tar -x -C /tmp/v/${c%%:*}; cp ios/SantiagoTests/SeenTests.swift /tmp/v/${c%%:*}/ios/SantiagoTests/; done
(cd /tmp/v/v14/ios/SantiagoTests && ls *.swift | grep -vE '^(WorldPicture|RepoFiles|SeenTests)\.swift$' | xargs rm)
build v14 /tmp/v/v14/ios SeenTests
count mine "$W/ios"; count v14 /tmp/v/v14/ios
(while sleep 45; do show; done) & shower=$!
cp ios/SantiagoTests/{StationTests,WorldLoadTests}.swift /tmp/v/was/ios/SantiagoTests/
build was /tmp/v/was/ios "(aStopIsThereWhereverTheMiddleOfItsSquareLies|theEyeIsNotLiftedByCoarseLandBesideThePicture|SeenTests)"
count was /tmp/v/was/ios
while pgrep -qf "SeenTests"; do sleep 10; done
kill $shower; show; say over
