# Made-up rides

Each file is a ride that nobody made: the fixes, vehicles, steps and plans of one of the iPhone's own tests (`apps/ios/SantiagoTests/Own*Tests.swift`), and what its Swift (`OwnTracker`) thought at each moment. `src/own/golden.rs` goes through the same and has to come to the same: the same vehicle and the same state half second by half second, and numbers within 5 cm and 0.1 s.

No recorded ride belongs here. The repository is public.

| | |
| --- | --- |
| `paths` | Encoded lines. A hop's `way` names its line by its place in this list. |
| `hops` | A vehicle between two stops. |
| `events` | `[when, {know, plan, fix, step or walks}]` |
| `says` | At `t`: `is` (the vehicle, flags, where it waits, a rival, why they are out, where they got off) and `n` (numbers), whenever `is` changes and every ten seconds. |

## Make them again

After a change of the Swift, on a Mac:

```sh
python3 make.py <checkout>/apps/ios <an empty folder> <a folder for the rides>
OWN_GOLDEN=<the folder for the rides> cargo test -p kante-rules they_come --release -- --nocapture
```

`make.py` puts the Swift files and their tests into a small package, with `OwnGolden.swift` in the tracker's place, which writes the rides down. It needs no Xcode project and takes some minutes. It makes about 3,000 rides (130 MB). A few of each kind stay here: small ones, about 3 MB in all.

A ride that uses what only the iPhone knows (the survey of the tracks, the tables of the trains, cable railways' loops) is left out, and the log says so.
