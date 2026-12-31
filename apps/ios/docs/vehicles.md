# The operators' vehicles

Trains, trams, buses, boats and cabins on the map look like the real ones: their lengths, fronts, windows, doors, roofs and colours. They are drawn by hand from published data (`scripts/vehicles`, whose
[README](../scripts/vehicles/README.md) says how to make one), without photographs, logos or lettering. How they are drawn, flat and in 3D, is the [map engine's](../../../docs/map-engine.md#vehicles); where they are and how they move is in [map.md](map.md#vehicles).

| File | What it does |
| --- | --- |
| `scripts/vehicles/made/<id>.svm` | One type or one operator's buses as they are made: shapes in two levels, painted pages, the view from above. Not in the app |
| `data/vehicles3d/<id>.bin`, `<id>-<n>.webp` | The same, packed for the map's engine ([models-3d.md](../../../docs/models-3d.md)). The app carries this folder |
| `data/vehicles3d/vehicles.json` | All cars with their sizes and doors. A car's place in the list is its number everywhere |
| `data/vehicles3d/fleet.json` | Formations (which cars, which of them turned round), operators, regions, and rules for which formation runs where |
| `Map/Model/VehicleRoster.swift` | Hands the two lists to the shared rules; finds the formations of a line |
| `Map/Model/VehicleMake.swift` | `VehicleMakes`: the make of a trip. `VehicleMake.looks`: which model each part is |

## Which vehicle a trip gets

By the operator's name as the timetable has it, then line, region, category and kind of traffic: the rule that says the most wins. Several formations on one line share its trips by how likely each is; a trip's own key decides, so it looks the same every
time and on every phone. Neither the timetable nor its live data says which train really comes: it is a likely one, not a promise.
An operator that is not in the table gets a neutral, light grey vehicle of its kind (`neutral-…`), never somebody else's colours. A rack railway's trains follow its rules for `rail` where it has none for `rack`: the timetable calls the same trains now this, now that.

## The file

`SVM2`, the length of the head (4 bytes), the head (JSON, filled up to 16 bytes), then its parts; `[where, packed, unpacked]` in the head says where: each page (LZMA, as an xz stream), each view from above (a PNG), and all shapes in one piece (deflate), car by car, level by level. Per car:
sizes, floor, lean of the front, which page, the faces' places in it, joint, doors, how many corners and numbers its two levels have. A level lies in columns, which makes it half as large: of each corner what its eight 16-bit words add to the corner before, first the first bytes of all, then their
second bytes, and so on; of each corner's number in the triangles how far it is below the highest so far, in the same way. All 326 files are 16.7 MB: the pages would be 2.3 MB more with deflate, the shapes 2.1 MB less with LZMA, but that takes six times as long to unpack.

A corner is 16 bytes: x, y, z in millimetres from the car's middle, the rail; material (0 painted, 1 plain, 2 lamp ahead, 3 lamp behind), openness to the sky, normal, the axle it turns about (0: none; `turns` in the head says where they are), and u and v or a colour.
The head also says where the bogies are (`bogies`, `shared`): only for the maker's check, the app does not read it.

`VehicleRosterTests` checks the lists against each other and against the timetable's operators (`scripts/vehicles/operators.json`). The engine's tests read the files.
