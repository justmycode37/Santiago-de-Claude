# The same answers?

For a change that must not change any answer (a smaller or quicker engine): asks the engines of two commits the same made-up
questions and compares every answer byte for byte. It knows nothing of how they work.

```sh
gh workflow run same-answers.yml --ref BRANCH                       # the branch against where it left main or ios2/v19
gh workflow run same-answers.yml -f old=COMMIT -f new=COMMIT        # any two
gh workflow run same-answers.yml -f new=COMMIT -f fault=true        # with small faults put in: it has to fail
python3 engine/tools/same-answers/same_answers.py commits OLD NEW --data DIR   # on this machine (Rust, Node with `npm ci`, protobuf)
```

A push to `engine/**` whose last commit says `[fault]` also puts them in (only into the program that the run builds).

It also runs on every push to `engine/**` that changes the engine. The run's page has the report; `results-…` has every part's
differences, each with its question.

- **Who is asked.** The client library through the C interface of the apps (`kante_session_…`), with files allowed, with kept files
  only, without a connection and while the phone is locked; and `kante serve` over HTTP. Each with the timetable alone (`client`,
  `server`) and with live data (`…-live`): made-up delays, cancellations, skipped stops, moved platforms and extra trips
  (`engine/client/delays.mjs`).
- **What is asked** (`questions.py`): every method of the API but `GetFormation` and `StreamVehicles`, from a seed. Places in cities, towns,
  the country, mountains, at lakes, cableways and borders; days, nights, the timetable's first and last days, the nights in which the
  clocks change; start and destination the same; questions that have to be refused. (There is no option for bicycles: `RideLeg.bikes`
  is compared.) Pages, trips and held journeys build on the old engine's answers.
- **No limit of ways**: both programs are built without it. With it, an engine leaves large questions to the server, and there is nothing to compare.
- **What may differ**: `INTENDED` in `same_answers.py`, each with its reason. All else fails, and so does a type of question that got
  too few answers to prove anything. Only the time a plan took and the program's own name are left out.
- **Time and memory** for each type, the two asked in turns on the same machine. *Own memory* does not count files that the system reads
  as they are needed. The same
  program against itself varies by up to about a tenth in both, and more in types with few answers: less than that means nothing.
- **How long**: about 20 minutes when an engine has to be built, 12 when not, 15 more when the release has to be made, and the wait for
  free runners.
- **The clock** stands still at 09:00 on a Tuesday of the release (libfaketime; without it, ages in live data can differ by a second).

## The release that is asked about

Made from public sources by `kante build` and `kante client` (without the maps of the countries around), once, then kept
for 90 days as artifacts that every branch's run takes (`same-answers-client-…`, `same-answers-server-…`). `DATA` in the workflow
names it: another word there makes a new one.
If a commit has another form of the files (`FORMAT`, a schema), its own program makes them from the same release: the answers have to stay the same all the same.
