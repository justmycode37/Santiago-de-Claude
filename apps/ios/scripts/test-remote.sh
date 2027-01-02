#!/bin/bash
# The iPhone's tests from a computer that is no Mac, on one it reaches: what needs Node and Rust is made here, and only files that are other ones go over, so that
# little is built again.
#   apps/ios/scripts/test-remote.sh logic [as test-logic.sh, e.g. --filter JourneyTests]
#   apps/ios/scripts/test-remote.sh app [as test-app.sh, e.g. MapHostTests]
#   SANTIAGO_MAC: what runs a command there (macos-ios exec; or "ssh mini")
#   SANTIAGO_MAC_DIR: a folder in its home, for this checkout alone
set -euo pipefail
what="${1:-logic}"
shift || true
case "$what" in logic | app) ;; *)
  sed -n '2,8s/^# \{0,1\}//p' "$0"; exit 2
  ;;
esac
ios="$(cd "$(dirname "$0")/.." && pwd)" root="$(cd "$(dirname "$0")/../../.." && pwd)"
export SANTIAGO_MAC="${SANTIAGO_MAC:-macos-ios exec}"
there="${SANTIAGO_MAC_DIR:-Developer/logic-$(basename "$root" | tr -cd 'A-Za-z0-9-')}"
work="$ios/.cache/remote"
mkdir -p "$work"

# The app is only drawn on a screen that somebody has open: behind a locked one, tests fail for what they wait for.
if [ "$what" = app ]; then
  # (-u: as if somebody were at it, so that it does not go off while Rust is built)
  # shellcheck disable=SC2016
  $SANTIAGO_MAC caffeinate -u bash -c '[ "$(stat -f %Su /dev/console)" = "$(id -un)" ] && ! ioreg -n Root -d1 | grep -q "CGSSessionScreenIsLocked\"=Yes"' || {
    echo "FAILED: the app tests need the Mac's screen: log in there, or unlock it" >&2; exit 1
  }
fi

# The messages in Swift. Their generator is a Swift program: it stays on the Mac, where generate-proto.mjs would keep it too, and is asked through the pipe.
messages() {
  local pins="$ios/Santiago.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" pin
  pin=$(node -p 'const { location: l, state: s } = JSON.parse(fs.readFileSync(process.argv[1])).pins.find((p) => p.identity === "swift-protobuf"); [l, s.version, s.revision].join(" ")' "$pins")
  # shellcheck disable=SC2086
  set -- $pin
  local cache="Library/Caches/Santiago/arm64/$3"
  $SANTIAGO_MAC bash -c "[ -x '$cache/protoc-gen-swift' ] || { set -e; mkdir -p '$cache'; cd '$cache'; rm -rf build; git clone --quiet --depth 1 --branch '$2' '$1' build
    [ \"\$(git -C build rev-parse HEAD)\" = '$3' ]; cd build; swift build -c release --product protoc-gen-swift >&2; mv .build/release/protoc-gen-swift ..; cd ..; rm -rf build; }"
  printf '#!/bin/sh\nexec $SANTIAGO_MAC %s/protoc-gen-swift "$@"\n' "$cache" >"$work/protoc-gen-swift"
  chmod +x "$work/protoc-gen-swift"
  PROTOC_GEN_SWIFT="$work/protoc-gen-swift" node "$ios/scripts/generate-proto.mjs"
}

strings=0
messages &
a=$!
target=aarch64-apple-darwin made=rules.dylib
[ "$what" != app ] || target=aarch64-apple-ios-macabi made=libkante_client.a
CARGO_TARGET_DIR="$work/target" CARGO_PROFILE_RELEASE_INCREMENTAL=true "$ios/scripts/rust-for-mac.sh" $target "$work/$made" &
b=$!
node "$ios/scripts/check-strings.mjs" || strings=$?
wait $a
wait $b

cat >"$work/rsh" <<'RSH'
#!/bin/sh
shift # (the name of the host, which the command knows)
exec $SANTIAGO_MAC "$@"
RSH
chmod +x "$work/rsh"
$SANTIAGO_MAC mkdir -p "$there/repo" "$there/tmp"
cd "$root"
# (by what is in them, and without their times: a file that is the same one stays as it was built)
{
  git ls-files -- . ':!apps/android'
  git ls-files -o --exclude-standard -- apps/ios shared
  echo apps/ios/Santiago/Kante/Generated/engine.pb.swift
} |
  while IFS= read -r f; do [ ! -f "$f" ] || printf '%s\n' "$f"; done | sort -u >"$work/files"
rsync -rlpc --files-from="$work/files" -e "$work/rsh" . "mac:$there/repo/"
rsync -pc -e "$work/rsh" "$work/$made" "mac:$there/"
# (what is no longer here goes there as well)
$SANTIAGO_MAC sh -c "cd '$there/repo' && find . -type f ! -path '*/.cache/*' ! -path '*/KanteEngine.xcframework/*' | sed 's,^\./,,' | sort" | LC_ALL=C sort >"$work/there"
LC_ALL=C sort "$work/files" | LC_ALL=C comm -13 - "$work/there" >"$work/gone"
[ ! -s "$work/gone" ] || tr '\n' '\0' <"$work/gone" | $SANTIAGO_MAC sh -c "cd '$there/repo' && xargs -0 rm -f"

ok=0
given=
[ $# = 0 ] || given=$(printf '%q ' "$@")
if [ "$what" = app ]; then
  # (put together again only when it is another one: Xcode links the app anew each time)
  $SANTIAGO_MAC bash -c "cd '$there' && new=\$(shasum libkante_client.a) && if [ \"\$new\" != \"\$(cat library.sum 2>/dev/null)\" ]; then
      cd repo/apps/ios/KanteEngine && rm -rf KanteEngine.xcframework && xcodebuild -create-xcframework -library ../../../../libkante_client.a -headers include -output KanteEngine.xcframework >/dev/null &&
      cd ../../../.. && echo \"\$new\" >library.sum; fi"
  $SANTIAGO_MAC bash -c "cd '$there' && export SANTIAGO_GENERATED=1 SANTIAGO_DERIVED=\"\$PWD/dd\" && exec caffeinate -di repo/apps/ios/scripts/test-app.sh $given" || ok=$?
  rm -rf "$work/app-tests"
  mkdir -p "$work/app-tests"
  $SANTIAGO_MAC sh -c "cd '$there/dd/app-tests' && tar -cf - *.log *.json" 2>/dev/null | tar -xf - -C "$work/app-tests" || true
  echo "all of it: $work/app-tests"
else
  $SANTIAGO_MAC bash -c "cd '$there' && export SANTIAGO_RULES=\"\$PWD/rules.dylib\" TMPDIR=\"\$PWD/tmp\" && exec caffeinate -i repo/apps/ios/scripts/test-logic.sh $given" || ok=$?
  $SANTIAGO_MAC sh -c "cat '$there'/tmp/santiago-logic-*/test.log" >"$work/test.log" || true
  echo "all of it: $work/test.log"
fi
[ $strings = 0 ] || {
  echo "FAILED: the texts listed at the top"; exit 1
}
exit $ok
