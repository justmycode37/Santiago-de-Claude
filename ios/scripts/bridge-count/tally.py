# tally.py <BridgeMesh.swift>: puts marks behind each step of the mesh, that count its triangles and its time
import sys
p=sys.argv[1]; t=open(p).read()
t=t.replace("nonisolated struct BridgeMesh {","import Darwin\nnonisolated(unsafe) var tally: [String: (n: Int, ns: UInt64)] = [:]\nnonisolated(unsafe) var tallyAt: UInt64 = 0\nnonisolated struct BridgeMesh {\n    private var last = 0\n    mutating func mark(_ n: String) { let now = made.reduce(0) { $0 + $1.count } / 3, at = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), was = tally[n] ?? (0, 0); tally[n] = (was.n + now - last, was.ns + at - tallyAt); last = now; tallyAt = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }\n",1)
def before(a,n,where=None):
    global t
    k=t.find(a,t.find(where) if where else 0); assert k>=0,a
    t=t[:k]+'mark("%s"); '%n+t[k:]
def after(a,n,where=None):
    global t
    k=t.find(a,t.find(where) if where else 0); assert k>=0,a
    k+=len(a); t=t[:k]+'; mark("%s")'%n+t[k:]
W="private mutating func whole("
after("let stand = plan(rest.line, structure, build, kind, thick: thick, own: own)","plan",W)
after("under: stand, thick: thick, sink: sink, ends: ends)","deck",W)
before("guard structure != .dam","apron",W)
before("for e in 0..<2 where rest.hangs[e] { cone","abutment",W)
before("fences(d, rest","cone",W)
after("fences(d, rest, kind, structure, own: own)","fences",W)
after("hold(stand, rest.line, kind, sink: sink, own: own)","hold \\(structure)",W)
after("contact(rest.line, stand)","contact",W)
before("let stand = plan","before whole",W)
before("guard let cell = index.cells","outside")
after("let plan = Plan(joints: joints, on: on, isLong: isLong)","who is on what")
before("whole(rest, b.structure","body: rest")
before("for i in pieces {\n","bodies")
before("let thick = min(Self.thick(p.way)","piece: rest")
before("if on == nil {\n","piece: ends")
before("for e in 0..<2 where rest.lands[e] { apron(d, e, tone: p.way","piece: deck on a body")
before("pack()\n    }","last one")
after('mark("last one"); pack()',"pack")
open(p,'w').write(t)

q=p.replace("BridgeMesh","BridgeEnds"); t=open(q).read()
before("for run in runs(line, own: own)","fences: line"); t=t.replace("for run in runs(line, own: own) {","let all = runs(line, own: own); mark(\"fences: runs\"); for run in all {",1)
open(q,'w').write(t)
