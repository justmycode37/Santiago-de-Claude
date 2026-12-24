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

- **Near** (from 17 pixels a metre) a car has all of its shape, at most 3,000 triangles, half of the cars below 1,450; from 4.5 on a simpler one, at most 520; further away it is the box of `TrafficShader` with the same pictures on it, 78 triangles or, below 12
  pixels a metre, 38. At most 100,000 triangles for all of them together, with what is hidden and their shades (`TrafficPart.most`): the nearest get their shapes first, the others stay boxes. All cars that are alike are one draw.
- **What is hidden** stays one draw of plain boxes in the lines' colours, half seen through, as before. So the line's colour is on the badge and on what is hidden, and the operator's on what is in the open.
- **Pages** are 1024 × 1024 pixels, ASTC 6 × 6 (0.6 MB with their smaller levels), in one array of 12 to 60 layers; a frame copies one of them. Alpha says what is glass: that takes some of the sky, and a warm light in the dark.
  Colours are a little calmer than the paint (`ModelShader.calm`), so that a train fits into the white and the dark map.
- **Loading** is all in the background, two files at a time, only what is in the picture. Until a file is there its cars are plain grey, then their colours come up within a quarter of a second. What nobody has seen for some seconds goes when its room is wanted.
- **Joints** between two cars, or the bellows of a tram or bus, are a box of rubber from one into the other, as wide as the smaller of the two says (`join`). Where one of the two ends has a cab there is none: nobody walks from one train through its nose into the next, nor from an engine into its coaches (`VehicleMake.Look.isJoined`).
- **Lamps** are white at the end that leads and red at the one that trails; where another car follows they are dark.
- **A funicular's car** has its front uphill, whichever way it goes (`VehicleMake.facesUp`): the Polybahn's open platform is always at the upper end.
- **The flat map** shows the cars from straight above (`top` in the file, a PNG of about 1 kB).

## The file

`SVM1`, the length of the head (4 bytes), the head (JSON, filled up to 16 bytes), then its parts, each deflated by itself; `[where, packed, unpacked]` in the head says where. Per car: sizes, floor, lean of the front, which page, the faces' places in it,
joint, doors, two levels, view from above. A corner is 16 bytes (`VehicleCorner`): x, y, z in millimetres from the car's middle, the rail; material (0 painted, 1 plain, 2 lamp ahead, 3 lamp behind), openness to the sky, normal, and u and v or a colour.

`VehicleRosterTests` reads every file, checks the lists against each other and against the timetable's operators (`scripts/vehicles/operators.json`), and draws some of them.
