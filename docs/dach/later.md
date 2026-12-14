# Follow-up work

## Search

- Reduce peak memory for the national places build. The 119 s run used 8.25 GB of heap and 11.59 GiB peak RSS. Places occupy 1.87 GB, stations 58 MB.
- Recheck warm Swiss latency on the combined index, especially the 63 queries without a position. The first paired run was about 8% slower at p50 and p95.
- Improve ordering for ambiguous station names and entrances. In station-only search 33 of 1,585 German queries ranked second or third. All 458 Austrian queries ranked first.
- Review the 53,681 German address points still missing a town or postcode after map matching, and the remaining reverse and category misses in [search.md](search.md).
