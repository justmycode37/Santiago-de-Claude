# Does the shader pack fit the joined sources?
set +e
cd "$W"; ios/scripts/shaders/check.sh > "$OUT/$N-pack.txt" 2>&1; echo "$(date +%H:%M:%S) pack, $?: $(tail -6 "$OUT/$N-pack.txt" | tr '\n' ' ' | cut -c1-900)"
