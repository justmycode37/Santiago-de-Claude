#!/bin/bash
# Runs `.github/live/step.sh` of each new commit on the side branch and puts what it writes into $OUT on a branch of its own, twice a minute.
set +e
branch=ios3/3d-loading-live; res=/tmp/res; export OUT=$res/out W="$GITHUB_WORKSPACE"
git config --global user.name "github-actions[bot]"; git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"
git init -q -b out $res; git -C $res remote add origin "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git"
git -C $res fetch -q --depth 1 origin $branch-out 2>/dev/null && git -C $res reset -q --hard FETCH_HEAD
mkdir -p $OUT
send() { (cd $res && git add -A out && ! git diff --cached --quiet && git commit -qm "Results" && git push -q origin HEAD:refs/heads/$branch-out) 2>&1 | tail -2; }
end=$(($(date +%s) + 8100)); last=; idle=$(date +%s); step=; n=$(ls $OUT | grep -Eo '^[0-9]+' | sort -n | tail -1); n=${n:-0}
while [ $(date +%s) -lt $end ]; do
  git fetch -q --depth 1 origin $branch && c=$(git rev-parse FETCH_HEAD); m=$(git log -1 --format=%s "$c")
  if [ -n "$step" ] && ! kill -0 $step 2>/dev/null; then wait $step; echo "ended, $? ($(date +%H:%M:%S))" >> $OUT/$n-step.txt; step=; idle=$(date +%s); fi
  if [ "$c" != "$last" ]; then
    case "$m" in *"[stop]"*) echo "stopped" >> $OUT/$n-step.txt; break ;; *"[now]"*) if [ -n "$step" ]; then pkill -9 -f step.sh; pkill -9 -f swift; kill -9 $step; wait $step; echo "ended for the next one" >> $OUT/$n-step.txt; step=; fi ;; esac
    if [ -z "$step" ]; then
      last=$c; n=$((n + 1)); git checkout -q -f "$c"; git clean -fdq ios .github
      echo "$c $m ($(date +%H:%M:%S))" > $OUT/$n-step.txt
      N=$n bash .github/live/step.sh >> $OUT/$n-step.txt 2>&1 & step=$!
    fi
  fi
  send
  [ -z "$step" ] && [ $(($(date +%s) - idle)) -gt 1200 ] && { echo "nothing new for 20 minutes" >> $OUT/$n-step.txt; break; }
  sleep 12
done
pkill -9 -f step.sh; pkill -9 -f swift; send; true
