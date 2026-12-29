# Shared trip links

Trips are shared without server-side storage by encoding a compact version-1 JSON payload as unpadded URL-safe Base64 (`-`, `_`, no `=`) in the `#trip=` fragment (or `?trip=` query parameter).

```json
{
  "v": 1,
  "f": { "i": "st:8507000", "n": "Bern", "y": 46.9488, "x": 7.4391 },
  "t": { "i": "st:8503000", "n": "Zürich HB", "y": 47.3779, "x": 8.5402 },
  "via": [{ "i": "st:8500218", "n": "Olten", "y": 47.3519, "x": 7.9077 }],
  "at": 1767000000,
  "ab": false,
  "w": ["IC8|st:8507000|1767000000|st:8503000"]
}
```

- `f`, `t`, `via`: origin, destination, and optional via stops (`i` station ID, `n` name, `y` latitude, `x` longitude).
- `at`, `ab`: departure/arrival Unix timestamp in seconds and `arrive_by` flag.
- `w`: wanted ride descriptors (`LINE|FROM_STATION|AIMED_DEP|TO_STATION`), converted to `PlanRequest.choose.wanted.rides` (`FROM_STATION|AIMED_DEP|TO_STATION|LINE`) when re-planning via the Kante engine.

Cross-platform test vectors live in [shared/fixtures/share-links.json](../shared/fixtures/share-links.json).
