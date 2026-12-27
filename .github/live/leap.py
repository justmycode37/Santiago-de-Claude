"""leap.py <FlatSightTests.swift>: writes down in aLeapIsNotBareForLong when the flat map comes and goes, and what the ground's pages were then."""
import sys
p=sys.argv[1]; s=open(p).read(); a=s.index("func aLeapIsNotBareForLong"); b=s.index("    /// 3D is left:",a); t=s[a:b]
def r(x,y):
    global t
    assert t.count(x)==1,(t.count(x),x); t=t.replace(x,y)
r("        r.covering = { shows = !$0; told.append($0) }\n",'''        var log: [String] = [], was = "", drawn = 0
        func note() {
            guard let l = r.context.ground as? LandPart else { return }
            let g = l.picture.pages, now = "\\(l.pictures) \\(g.bare > 0 ? "bare" : "covered")"
            drawn += 1
            if now != was { was = now; log.append("\\(drawn): \\(now), wanted \\(g.wanted), lacking \\(g.lacking), bare \\(g.bare), strain \\((g.strain * 100).rounded() / 100), tiles \\(l.store.slots.count)") }
        }
        r.covering = { shows = !$0; told.append($0); log.append("\\(drawn): \\($0 ? "COVERS" : "FLAT MAP BACK")") }
''')
r("{ gate.letOne(); return !shows &&","{ note(); gate.letOne(); return !shows &&")
r("            await p.draw(there)\n            frames += 1\n",'''            await p.draw(there)
            note()
            frames += 1
''')
r("            gate.letOne()\n            frames += 1\n",'''            note()
            gate.letOne()
            frames += 1
''')
r("        r.context.feed.rest()\n",'''        print("LEAP \\(told == [true, false, true] && isDone ? "good" : "BAD") \\(isDone) \\(told) blend \\(r.blend), \\(frames) frames | " + log.joined(separator: " | "))
        r.context.feed.rest()
''')
open(p,"w").write(s[:a]+t+s[b:])
