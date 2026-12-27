# The map comes to rest: its test, red as it was; then the count with that in every view, against version 14's list and version 15.
set +e
cd "$W"; S="${TMPDIR%/}"; export QUIET=90 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
path() { echo "$S/santiago-logic-$(cd "$1" && pwd | shasum | cut -c1-8)"; }
get() { rm -rf "/tmp/v/$1"; mkdir -p "/tmp/v/$1"; if [ "$2" = here ]; then cp -R ios "/tmp/v/$1/ios"; else for i in 1 2 3 4 5 6; do git fetch -q --depth 1 origin "$2" && break; sleep 3; done; git archive "$2" ios | tar -x -C "/tmp/v/$1"; fi; }
few() { (cd "/tmp/v/$1/ios/SantiagoTests" && ls *.swift | grep -vE '^(WorldPicture|RepoFiles|SeenTests)\.swift$' | xargs rm); cp ios/SantiagoTests/SeenTests.swift "/tmp/v/$1/ios/SantiagoTests/"
  # (the compiler falls over this class's own deinit when it optimises)
  sed -i '' 's/^    @ObservationIgnored private var refusals = 0$/&\
    nonisolated deinit {}/' "$(find "/tmp/v/$1/ios/Santiago" -name WhenUnlocked.swift)"; grep -c "nonisolated deinit" "$(find "/tmp/v/$1/ios/Santiago" -name WhenUnlocked.swift)"; }
mkdir -p /tmp/v /tmp/tiles; rm -f /tmp/v/here.txt /tmp/v/v15.txt
was=7ddc06421ad0dd9ad581255611b12e441eda24e0; v14=e4bee2d943506bd9aff2c33e197505dddfaff3bb
quick() { # name: makes the package without running anything, then builds it optimised
  local w; w=$(path /tmp/v/$1/ios); echo "$w" > /tmp/v/$1.path
  # (its folder and its Package.swift only: a filter nothing fits, and no build that is not optimised)
  (cd /tmp/v/$1 && sed 's/^log="\$work\/test.log".*/exit 0/' ios/scripts/test-logic.sh > ios/scripts/only-folder.sh && bash ios/scripts/only-folder.sh > /dev/null 2>&1)
  (cd "$w" && swift build --build-tests -Xswiftc -O > /tmp/v/$1.build 2>&1); say "$1: $(tail -1 /tmp/v/$1.build | cut -c1-200)"; tail -c 30000 /tmp/v/$1.build > "$OUT/$N-build-$1.txt"; grep -aE "error:|^4\. |^5\. |deinit" /tmp/v/$1.build | sort -u | head -12 | cut -c1-300
}
count() { # name most
  (cd "$(cat /tmp/v/$1.path)" && SEEN_MOST=$2 SANTIAGO_RESOURCES=/tmp/v/$1/ios/Santiago/Resources/Data SANTIAGO_LANDMARKS=/tmp/v/$1/ios/Santiago/Resources/Landmarks SEEN=/tmp/v/$1.txt SEEN_TILES=/tmp/tiles swift test --skip-build -Xswiftc -O --filter SeenTests > /tmp/v/$1.run 2>&1; say "$1 ended, $?: $(grep -aE 'Test run|recorded|error' /tmp/v/$1.run | tr '\n' ' ' | cut -c1-500)") &
}
show() {
  [ -f /tmp/v/here.txt ] || return
  python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/here.txt > "$OUT/$N-mine.txt" 2>&1
  gzip -c /tmp/v/here.txt > "$OUT/$N-here.gz"
  [ -f /tmp/v/was.txt ] && gzip -c /tmp/v/was.txt > "$OUT/$N-was.gz" && python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/was.txt > "$OUT/$N-was.txt" 2>&1
  [ -f /tmp/v/v15.txt ] || return
  python3 .github/live/compare.py /tmp/v/v15.txt /tmp/v/here.txt > "$OUT/$N-here.txt" 2>&1
  python3 .github/live/compare.py /tmp/v/v15.txt /tmp/v/was.txt > "$OUT/$N-was15.txt" 2>&1
  for v in v15 here; do [ -f /tmp/v/$v.txt ] && gzip -c /tmp/v/$v.txt > "$OUT/$N-$v.gz"; done
}
rm -f /tmp/v/copied
(while sleep 45; do show; done) & shower=$!
mv ios/SantiagoTests/SeenTests.swift /tmp/v/SeenTests.keep
(
  # version 15 is built but for the count's own file
  cp /tmp/v/SeenTests.keep /tmp/v/v15/ios/SantiagoTests/SeenTests.swift
  w="$(cat /tmp/v/v15.path)"; (cd "$w" && swift build --build-tests -Xswiftc -O > /tmp/v/v15.build 2>&1); say "v15: $(tail -1 /tmp/v/v15.build | cut -c1-200)"; grep -aE "error:" /tmp/v/v15.build | sort -u | head -8 | cut -c1-300; count v15 200
  rm -rf /tmp/v/mine/ios/Santiago; cp -R ios/Santiago /tmp/v/mine/ios/Santiago; : > /tmp/v/copied; cp /tmp/v/SeenTests.keep /tmp/v/mine/ios/SantiagoTests/SeenTests.swift
  sed -i '' 's/^    @ObservationIgnored private var refusals = 0$/&\
    nonisolated deinit {}/' "$(find /tmp/v/mine/ios/Santiago -name WhenUnlocked.swift)"
  w="$(cat /tmp/v/mine.path)"; (cd "$w" && swift build --build-tests -Xswiftc -O > /tmp/v/here.build 2>&1); say "here: $(tail -1 /tmp/v/here.build | cut -c1-200)"; grep -aE "error:" /tmp/v/here.build | sort -u | head -12 | cut -c1-300
  ln -sfn /tmp/v/mine /tmp/v/here; echo "$w" > /tmp/v/here.path; count here 200; wait
) & counting=$!
ios/scripts/test-logic.sh --filter 'withHousesOnItTheMapRests|offlineTheMapRests|coarseLandBesideThePicture|housesOnLandThatStaysCoarse' > "$OUT/$N-green.txt" 2>&1; say "with it: $(grep -a 'Test run\|error:' "$OUT/$N-green.txt" | tr '\n' ' ' | cut -c1-600)"
while [ ! -f /tmp/v/copied ]; do sleep 2; done
python3 - <<'PY'
p="ios/Santiago/World/Ground/LandPart.swift"; s=open(p).read(); a="        if predicting { isComing = "; assert s.count(a)==1
i=s.index(a); j=s.index("\n",i); line=s[i:j]; s=s[:i]+"        isComing = !isFull && "+line[len(a):].rstrip()[:-1].rstrip()+s[j:]; open(p,"w").write(s)
p="ios/Santiago/World/Ground/LandPart.swift"; s=open(p).read(); a="let beside = isFull ? [] : around.wishes"; assert s.count(a)==1; open(p,"w").write(s.replace(a,"let beside = true ? [] : around.wishes"))
PY
ios/scripts/test-logic.sh --filter 'withHousesOnItTheMapRests|coarseLandBesideThePicture' > "$OUT/$N-red.txt" 2>&1; say "as it was, and with nothing asked for beside the picture: $(grep -a 'Test run\|recorded\|error:' "$OUT/$N-red.txt" | tr '\n' ' ' | cut -c1-1500)"
wait $counting; kill $shower; show; say over
