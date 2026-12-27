import pathlib,sys
if sys.argv[1]=="nothing": sys.exit()
f,a,b={"marker":("LandMesh","let isQuay = next < quays.count && quays[next] == i","let isQuay = true"),"unmoved":("LandCut","guard !here.isEmpty || !bare.isEmpty || !c.isAsItWas else { return blob }","")}[sys.argv[1]]
p=pathlib.Path(f"Sources/Santiago/{f}.swift"); t=p.read_text(); assert t.count(a)==1; p.write_text(t.replace(a,b))
