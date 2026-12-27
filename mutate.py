import sys,pathlib
M={'above': ('TunnelFloors', ', a.metres <= above {', ' {'), 'skirt': ('LandMesh', 'where t - s >= 1 {', 'where t - s >= 1 && !here.contains(where: { $0.from < (s + t) / 2 && $0.to > (s + t) / 2 }) {'), 'lid': ('LandCut', 'if c.hasLid { cover(outer) }', ''), 'lidmove': ('LandMesh', '(i < lidPoint ? nil : above.find(u, w, over, small, big, isLid: true)) ?? above.find(u, w, over, small, big)', 'above.find(u, w, over, small, big)'), 'lap': ('TunnelMesh', 'static let lap = 0.06', 'static let lap = 0.0'), 'ledge': ('TunnelMesh', 'add([(-wide, -Self.lap), (wide, -Self.lap), (wide, deep), (-wide, deep)]', 'if deep < 0 { add([(-wide, -Self.lap), (wide, -Self.lap), (wide, deep), (-wide, deep)]'), 'nearest': ('TunnelPart', 'static let sure = (fronts: 1000.0, others: 500.0)', 'static let sure = (fronts: 0.0, others: 0.0)'), 'picture': ('TunnelPart', 'else if sees(s, 0) { isBad = true }', 'else { isBad = true }'), 'cells': ('LandCut', 'let all = outer + self.mouth', 'let all = outer'), 'nan': ('TunnelFloors', 'v.isNaN ? 0 : Int32(max(-1e9, min(1e9, (v / cell).rounded(.down))))', 'Int32((v / cell).rounded(.down))')}
f,a,b=M[sys.argv[1]]
p=pathlib.Path(f'Sources/Santiago/{f}.swift'); s=p.read_text(); s=s.replace(a,b)
if sys.argv[1]=='ledge':
    i=s.index(b); j=s.index('\n',i); s=s[:j]+' }'+s[j:]
p.write_text(s)
