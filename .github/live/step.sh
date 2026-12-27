# The count, with optimised builds.
set +e
cd "$W"; S="${TMPDIR%/}"; export QUIET=90 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
path() { echo "$S/santiago-logic-$(cd "$1" && pwd | shasum | cut -c1-8)"; }
get() { rm -rf "/tmp/v/$1"; mkdir -p "/tmp/v/$1"; if [ "$2" = here ]; then cp -R ios "/tmp/v/$1/ios"; else for i in 1 2 3 4 5 6; do git fetch -q --depth 1 origin "$2" && break; sleep 3; done; git archive "$2" ios | tar -x -C "/tmp/v/$1"; fi; }
few() { (cd "/tmp/v/$1/ios/SantiagoTests" && ls *.swift | grep -vE '^(WorldPicture|RepoFiles|SeenTests)\.swift$' | xargs rm); cp ios/SantiagoTests/SeenTests.swift "/tmp/v/$1/ios/SantiagoTests/"
  # (the compiler falls over this class's own deinit when it optimises)
  sed -i '' 's/^    @ObservationIgnored private var refusals = 0$/&\
    nonisolated deinit {}/' "$(find "/tmp/v/$1/ios/Santiago" -name WhenUnlocked.swift)"; grep -c "nonisolated deinit" "$(find "/tmp/v/$1/ios/Santiago" -name WhenUnlocked.swift)"; }
mkdir -p /tmp/v /tmp/tiles; rm -f /tmp/v/*.txt; grep -aE "While|Stack dump|^[0-9]+\.|compile command|error:" /tmp/v/mine.build | head -30 | cut -c1-300 > "$OUT/$N-crash.txt"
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
  [ -f /tmp/v/v14.txt ] || return
  python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/mine.txt > "$OUT/$N-mine.txt" 2>&1
  [ -f /tmp/v/was.txt ] && python3 .github/live/compare.py /tmp/v/v14.txt /tmp/v/was.txt > "$OUT/$N-was.txt" 2>&1
  for v in v14 mine was; do [ -f /tmp/v/$v.txt ] && gzip -c /tmp/v/$v.txt > "$OUT/$N-$v.gz"; done
}
(while sleep 45; do show; done) & shower=$!
get mine here; few mine; quick mine; count mine 10000
get v14 $v14; few v14; quick v14; count v14 10000
get was $was; few was; quick was; count was 120
sleep 20; while pgrep -qf "filter SeenTests"; do sleep 10; done
kill $shower; show; say over
