# Made-up rides

Each file is a ride that nobody made: the fixes, vehicles, steps and plans of one of the iPhone's own tests, and what its Swift tracker thought at each moment, before the iPhone too went over to the rules in Rust. `src/own/golden.rs` goes through the same and has to come to the same: the same vehicle and the same state half second by half second, and numbers within 5 cm and 0.1 s.

No recorded ride belongs here. The repository is public.

| | |
| --- | --- |
| `paths` | Encoded lines. A hop's `way` names its line by its place in this list. |
| `hops` | A vehicle between two stops. |
| `events` | `[when, {know, plan, fix, step or walks}]` |
| `says` | At `t`: `is` (the vehicle, flags, where it waits, a rival, why they are out, where they got off) and `n` (numbers), whenever `is` changes and every ten seconds. |

They say what the Swift did, not what is right. Where a rule is changed on purpose, the rides it concerns go, and a test beside the rule takes their place.

## All of them

These are a few of each kind. All 3,039 (130 MB) can be made on a Mac from the last commit that had the Swift, 47f531710, which also has the program for it:

```sh
git worktree add --detach ../own-swift 47f531710
python3 ../own-swift/engine/rust/crates/rules/tests/own/make.py ../own-swift/apps/ios <an empty folder> <a folder for the rides>
OWN_GOLDEN=<the folder for the rides> cargo test -p kante-rules they_come --release -- --nocapture
```

None of them uses what only the iPhone measures: the survey of the tracks, the tables of the trains, the loops of cable railways. `own.rs` has a test of its own for that.
