# Cableways

Masts, ropes and cabins in the 3D map.

## How they are drawn (`World/Cableways/`, `World/Model/Cableway*.swift`)

`CablewayRope` is one line in space: over its supports, with the sag between them, in straight pieces that are nowhere more than 0.2 m off the curve. What is drawn of a rope and what hangs on it are the same pieces, so a cabin's grip is always on its rope.

**What is measured, and what is only usual.** Measured (or of the file's own word, `isMeasured`): where each support stands, its kind, how high the rope is on it, the sag. Usual, and nowhere measured:
- how stout a mast of its height is (a tube 0.3 m + 1.15 % of its height in radius at the foot, at most 1.3 m, two thirds of that at the head), how a crossarm, its sheaves and a tower's bars look;
- how thick the ropes are (carrying ropes 52 mm, hauling ones 26 to 42 mm) and how far apart those of one direction hang (0.8 m; a funitel's 3.2 m);
- on which of the two ropes a direction goes: on its right, as on roads. No open data says which way round a rope runs.

**Supports** (`CablewayMesh`) are made of nothing but straight bars of 32 bytes, square or round; the graphics chip makes their triangles (`CablewayShader`: 12 a square one, 24 a round one).
- *Tube*: a tapered round mast, crossarm, a train of sheaves under each rope as steep as the rope is there, the frames that lift the rope off.
- *Lattice*: four legs that come closer to each other, crossed bars in fields as high as wide, an arm of its own with struts, saddles for the carrying ropes. A 3S's masts are drawn so too, also where the survey calls them tubes: nothing of 50 to 63 m that carries two ropes for each direction stands on one leg.
- *Portal*: two masts and a beam. *Rock*: a low block with saddles. *Bend*: nothing stands there.
- *Station*: only the wheel the rope goes round and its column, at both ends of what goes round. There is no house but swissBUILDINGS3D's; the rope ends in it.

A mast stands about square to its rope, as real ones do (`lean`: how far its foot is from right under its head, `foot`: the land there; so the first one of the Säntis is 58 m long, though its rope is 68 m above the land below it), its crossbars level, turned to halve the angle the line makes. It goes 4 m into the ground as that was measured, so nothing has to wait for the land or move when it gets finer.

*Drag lifts and ropeways for goods* are two in three lines, and nobody looks for them from afar: fewer bars, in full from half as far, and masts and ropes to 2.5 km only.

**From near and from afar.** Within 900 m (a lattice tower 1.7 times that) all bars are drawn, beyond it a mast is one or two, a tower its legs and every other cross. Small bars get thinner until nothing is left before they are left out, and none is ever thinner than most of a pixel. Masts are seen to 7 km (4 km with lighter land), low ones less far.

**Ropes** are lines of their true width that always face the eye. Thinner than a pixel they stay a pixel wide and get paler instead, by less than they are thinner (to the power of 0.6), and fade between 3.5 and 7 km: no flicker, no gap, and not fat from afar.

**The map's own line.** The flat map paints cableways on the land as dark lines (`l2_public_transport_aerialway`: cable cars, gondolas, chairlifts). In 3D the ground's near pages leave out each that one of our ropes goes along (at least three of five places within 25 m of it, `GroundDrawing.roped`); what the file does not have, such as lifts beyond the border, stays painted. From level 13 on up (`GroundPages.cableways`), some 13 km away and more, the pages have them as ever. Between the ropes' end and there a cableway is one thin line at the height of its ropes (`CablewayMesh.Corner.mark`): it comes from 1.5 to 4.5 km as the ropes go, and goes where the coarse pages begin. So on the way out ropes become a line in the air and that one on the land, one fading into the other. Over the photos it is the same line, and nothing takes its place beyond.

**One neighbourhood instead of squares.** Bridges are drawn in squares, one draw each; that would have cost cableways 30 draws and more in a ski area. Here all lines within 9.4 km, and of those up to 17.4 km the one line they are from there, are one piece of memory, made in the background and anew when the camera has gone on by 1.2 km. In each frame the masts and the pieces of rope in the picture are chosen, and that is **four draws**, however many lines there are.

## What hangs on them (`CablewayRide`, `CablewayWay`, `RideHeights`)

A ride of the timetable's modes cableway and lift looks for its line by its two stops (`CablewayFile.line(near:_:)`, 220 m at most from a station; all 653 lines with stops of their own find themselves). Its way may be a straight line or only roughly the rope's: what counts of it is how much of it is done, and that share of the rope between the two stations is where the cabin is. Between two stations of a longer line it is that part of the rope, and in a station it goes over from one rope to the next within 12 m.

- **Height**: the rope's, less the cabin's arm (`CablewayArm`: from the floor to the grip, as each model has it; 6.4 m for a plain one). The bar from the roof to the rope is drawn too, so it hangs on something also where the model is a box from afar. It is level, turned as the rope goes, and has no shade under it.
- **Side**: on the right rope of its direction (`VehicleLayout.Held.rope`). On the flat map it stays on the timetable's way as ever; when the map is tilted it glides over within half a second, as buses do to their decks.
- **Badge, camera, journey**: the badge stands over the cabin; the camera that follows a cabin goes along at its height (`WorldRenderer.lead`), where before it looked at the ground up to 200 m below; the journey's line of such a ride goes on the rope (`WorldWay.rope`).
- **No rope known**: 20 of the timetable's stops, about ten small ropeways of single houses and villages (Oberschan–Hotel Alvier, Tristelen–Hartmanix). No rope or mast is drawn there, but the cabin does not glide along the ground: it goes straight from station to station on a taut line that clears what sticks out of the land, its floor at least 9 m above that away from the stations (`CablewayRope.init(taut:_:over:)`). That height is an assumption. The line of a journey there lies on the land.
- **Trees** (`CablewayLanes`): the scan has the cut lane nearly everywhere. Of 16 lines through woods crowns reach into the cabins' way at eight, at six of these only one to five, at the two of Kriens–Fräkmüntegg a hundred; how wide a crown is was never measured. Under a cabin's way none is drawn higher than 1.5 m below its floor.

**Cabins that are not in the timetable are not shown.** A gondola lift that runs has cabins all along its rope, and the file knows how many. But the app does not know of a line whether it runs now: the timetable has no such word for most of them, and the lifts' states (`LiftStates`) are asked for only by those who switch that on. A row of cabins over a lift that is closed would be made up.
