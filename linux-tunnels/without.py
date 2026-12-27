# without.py <cure>: the package without one of the cures: the new test has to fail
import pathlib,sys
f,a,b={"block":("LandMesh","static let keptQuays = 8","static let keptQuays = 4"),"place":("LandMesh","var south: UInt16 { y & 0x7fff }","var south: UInt16 { y }"),
       "check":("LandStore","blob.size(LandSheet.keptQuays) > 0 ? .max : 32767","32767"),
       "turn":("DecodePool","activeSlow == 0 && past >= Self.mostPast ? best(isSlow: true) : nil","Int?.none"),"alone":("DecodePool","activeSlow == 0 && past","past"),
       "head":("LandStore","$0.count == 12 && $0[8] != Float(above)","$0.count == 12 && $0[8] != Float(above) && parseBaked(key, blob) != nil"),
       "strips":("LandTree","        room = max(256, all.count * 2)","        if all.count > 256 { all = [:] }")}[sys.argv[1]]
p=pathlib.Path(f"Sources/Santiago/{f}.swift"); t=p.read_text(); assert t.count(a)==1,(t.count(a),a); p.write_text(t.replace(a,b))
