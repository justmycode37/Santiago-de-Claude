# without.py <cure>: the package without one of the cures: the new test has to fail
import pathlib,sys
f,a,b={"block":("LandMesh","static let keptQuays = 8","static let keptQuays = 4"),"place":("LandMesh","var south: UInt16 { y & 0x7fff }","var south: UInt16 { y }"),
       "check":("LandStore","blob.size(LandSheet.keptQuays) > 0 ? .max : 32767","32767")}[sys.argv[1]]
p=pathlib.Path(f"Sources/Santiago/{f}.swift"); t=p.read_text(); assert t.count(a)==1; p.write_text(t.replace(a,b))
