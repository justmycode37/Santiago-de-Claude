# The operators' vehicles

Trains, trams, buses, boats and cabins on the map look like the real ones: their lengths, fronts, windows, doors, roofs and colours. They are drawn by hand from published data (`scripts/vehicles`, whose
[README](../scripts/vehicles/README.md) says how to make one), without photographs, logos or lettering. How they lie in the 3D world is in [map-3d.md](map-3d.md#vehicles), where they are and how they move in [map.md](map.md#vehicles).

| File | What it does |
| --- | --- |
| `Resources/Vehicles/<id>.svm` | One type or one operator's buses: shapes in two levels, painted pages, the view from above. Read by `World/Model/VehicleModel.swift` |
| `Resources/Vehicles/vehicles.json` | All cars with their sizes and doors. A car's place in the list is its number everywhere in the app |
| `Resources/Vehicles/fleet.json` | Formations (which cars, which of them turned round), operators, regions, and rules for which formation runs where |
| `Map/Model/VehicleRoster.swift` | Reads the two lists; finds the formations of a line |
| `Map/Model/VehicleMake.swift` | `VehicleMakes`: the make of a trip. `VehicleMake.looks`: which model each part is |
| `World/Traffic/TrafficModels.swift` | Brings models to the graphics chip when one is first seen, and gives them back |
| `World/Traffic/ModelShader.swift` | How they are lit |
| `Map/VehicleTops.swift`, `VehicleArt.swift` | Their pictures from above, for the flat map |

## Which vehicle a trip gets

By the operator's name as the timetable has it, then line, region, category and kind of traffic: the rule that says the most wins. Several formations on one line share its trips by how likely each is; a trip's own key decides, so it looks the same every
time and on every phone. Neither the timetable nor its live data says which train really comes: it is a likely one, not a promise.
An operator that is not in the table gets a neutral, light grey vehicle of its kind (`neutral-…`), never somebody else's colours. A rack railway's trains follow its rules for `rail` where it has none for `rack`: the timetable calls the same trains now this, now that.

## Drawing

- **Near** (from 17 pixels a metre) a car has all of its shape, at most 3,000 triangles, half of the cars below 1,450; from 4.5 on a simpler one, at most 520; further away it is the box of `TrafficShader` with the same pictures on it, 78 triangles or, below 6
  pixels a metre, 38. All cars that are alike are one draw.
- **A train is one thing.** Whether it is a model or a box is decided once for all its cars, by its nearest one and only if there are triangles and draws for each of them (`TrafficPart.prepare`); how fine a shape each car has is its own. Vehicles the world has no room for in a frame stay the map's (`TrafficPart.share`).
- **Nothing jumps.** Over 15 % of its size one shape takes the place of the other, sample by sample (`Coach.mix`), and a model that has just come takes the box's in a quarter of a second. Where there are too many, all get their finer shapes only from nearer on (`ModelReach`), a few per cent
  a frame, and back again when there is clearly room: at most 100,000 triangles for all of them together, with their shades and what lets the hidden ones through, 50,000 of those for whole shapes, and 120 kinds of shapes (`TrafficPart.most`), or as many as the frame has draws left. The buildings leave the vehicles the draws they
  had in the frame before (`WorldContext.vehicleCalls`). Whoever comes too late for all of its shape gets the simpler one, or stays a box; none is missing. The buildings take draws back only when the vehicles need clearly fewer, or those at the edge would come and go with every bus.
- **What is hidden** is the same vehicle at half its strength, with its own shape and livery ([map-3d.md](map-3d.md), "Vehicles"): it is not drawn a second time. So the line's colour is on the badge, and the operator's on the vehicle, hidden or not.
- **Pages** are 1024 × 1024 pixels, ASTC 6 × 6 (0.6 MB with their smaller levels), in pieces of 6 layers, ten at most (38 MB). Alpha says what is glass: that takes some of the sky, and a warm light in the dark.
  Colours are a little calmer than the paint (`ModelShader.calm`), so that a train fits into the white and the dark map.
- **Loading** is all in the background, two files at a time, only what is in the picture: reading, unpacking (2 ms for half of the files, 5 ms at most, on a Mac), the buffer the pages are copied from, and another piece of texture when one is needed. A frame copies one page, and writes the
  cars' table (120 kB) into the next of four buffers: it makes nothing. Until a file is there its cars are plain grey. One that cannot be read leaves them plain, in their line's colour, and is tried again after half a minute, unless it is not the file the list speaks of.
- **No room.** All pages taken, and all of them in the picture: what comes then stays plain and is not read again until there is room for it (`TrafficModels.hasRoom`), so a map at rest stays at rest. What is being read when the map goes to sleep or gets flat, or when memory is
  short, is left: it takes nothing and asks for no frame.
- **Giving back.** What nobody has seen for some seconds goes when its room is wanted. After a memory warning, or behind another page, all goes that was not in the last picture, and every piece of texture nothing is left in; when the map is flat for a while, everything.
- **Joints** between two cars, or the bellows of a tram or bus, are a box of rubber from one into the other, as wide as the smaller of the two says (`join`). Where one of the two ends has a cab there is none: nobody walks from one train through its nose into the next, nor from an engine into its coaches (`VehicleMake.Look.isJoined`).
- **Lamps** are white at the end that leads and red at the one that trails; where another car follows they are dark.
- **A funicular's car** has its front uphill, whichever way it goes (`VehicleMake.facesUp`): the Polybahn's open platform is always at the upper end. In the world its heights say which way that is, on the flat map the survey does (`FunicularTracks.climbs`).
- **On a slope** nothing is drawn out: the map says where a part begins and ends as seen from above, and `Traffic.closeUp` gives each part and each gap its real length along the slope, from the middle one on. A gap is as steep as the cars it joins; where the heights have a step the next car still stands on its own. What hangs on a rope is level, over the higher one of its ends (`VehicleMake.hangs`).
  The drums of the Stoosbahn turn on their frame: a corner may belong to one of at most four axles about which it stays level (`turns`), worked out in the shader from how steep the car lies.
- **The flat map** shows the cars from straight above (`top` in the file, a PNG of about 1 kB). Tilted without the world (it is loading, or was given up in the background) the same layers get the sides and ends out of the painted pages as well (`VehicleTops.Walls`): the roof of a model never stands on plain walls. They are read two files at a time, unpacked in the background, and those that are not in the picture go when all are more than 12 MB, with a memory warning and in the background (`VehicleTops`); what is drawn already stays (`VehicleArt`). They are drawn a few in each
  frame, and the whole vehicle goes over to them at once. While they are read only the badge of a new one is there, for 0.6 s at most, then a plain one; one that is seen already stays what it is. On a map that is just being tilted it lies flat until its walls are read, too. Those of the vehicle that is followed or open are kept while 3D draws it.

## The file

`SVM2`, the length of the head (4 bytes), the head (JSON, filled up to 16 bytes), then its parts; `[where, packed, unpacked]` in the head says where: each page (LZMA, as an xz stream), each view from above (a PNG), and all shapes in one piece (deflate), car by car, level by level. Per car:
sizes, floor, lean of the front, which page, the faces' places in it, joint, doors, how many corners and numbers its two levels have. A level lies in columns, which makes it half as large: of each corner what its eight 16-bit words add to the corner before, first the first bytes of all, then their
second bytes, and so on; of each corner's number in the triangles how far it is below the highest so far, in the same way. All 326 files are 16.7 MB; the pages would be 2.3 MB more with deflate, the shapes 2.1 MB less with LZMA, but that takes six times as long to unpack.

A corner is 16 bytes (`VehicleCorner`): x, y, z in millimetres from the car's middle, the rail; material (0 painted, 1 plain, 2 lamp ahead, 3 lamp behind), openness to the sky, normal, the axle it turns about (0: none; `turns` in the head says where they are), and u and v or a colour.
The head also says where the bogies are (`bogies`, `shared`): only for the maker's check, the app does not read it.

`VehicleRosterTests` reads every file, checks the lists against each other and against the timetable's operators (`scripts/vehicles/operators.json`), and draws some of them.
