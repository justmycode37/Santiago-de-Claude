#!/bin/bash
# count.sh: counts and times the bridges' meshes of three towns, as they were before and as they are
cd "$(dirname "$0")/../../.."; T=$(mktemp -d); H=ios/scripts/bridge-count; M=ios/Santiago/World/Model; mkdir $T/new $T/old
cp $M/Bridge{Deck,Ends,File,Joints,Lanes,Mesh,Stand}.swift $T/new/; cp $H/old/*.swift $T/old/
for v in new old; do cp $M/LocalFrame.swift $M/LandGrid.swift $T/$v/
python3 -c 'import sys; t=open(sys.argv[1]).read().split("/// The land under a square'"'"'s bridges")[0]; open(sys.argv[1],"w").write(t)' $T/$v/BridgeMesh.swift
awk '/^nonisolated struct TileKey/,/^}/' $M/TileQueue.swift > $T/$v/TileKey.swift; done
cp -r $T/new $T/talk; python3 $H/tally.py $T/talk/BridgeMesh.swift
for v in old new talk; do echo "== $v"; swiftc -O -wmo $([ $v = talk ] && echo -D TALLY; [ $v = old ] && echo -D OLD) -target arm64-apple-macos15 -swift-version 5 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault -module-name Mesh $T/$v/*.swift $H/main.swift -o $T/mesh-$v 2> $T/$v.err || grep error: $T/$v.err | sort -u | head -20
for f in ios/Santiago/Resources/Data/Map/bridges.bin $NEW; do echo "-- $f"; $T/mesh-$v $f; done; done
