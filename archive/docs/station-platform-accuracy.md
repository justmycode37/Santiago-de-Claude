# Horizontal accuracy of station platform outlines

Thirty-two of the original 59 outliers are now within 5 m on the SBB kerb comparison. Two more improved but remain above 5 m. The review changed 34 station layouts. The other 1,757 generated layouts match the previous snapshot.

## What was measured

For each station, the audit measures the horizontal distance from each distinct SBB kerb sample to the nearest rendered platform polygon boundary. The value in the table is the 95th percentile of those distances. Both runs use the same points, station names, local metre projection and rendering precision. Only polygons identifiable as mapped platform footprints qualify. Schematic strips generated from the SBB points themselves, access paths and indoor floors are excluded. The comparison covers 744 stations in total, including 23,568 distinct kerb samples at the 59 stations below. [SBB BehiG kerb samples](https://data.sbb.ch/explore/dataset/21196_behig-haltekantepunkt/)

The SBB points helped select which platform polygons to update. These numbers therefore measure agreement with that reference. They do not establish independently surveyed positional accuracy. The nearest boundary can belong to a different platform or floor. Heights, entrances, walking routes and the other stations are outside this measurement.

## How the geometry changed

The source is the February 2026 swissTLM3D release, layer `TLM_VERKEHRSBAUTE_PLY`, object type `Perron`. The builder uses 38 source polygons. Eight add a missing footprint, 23 replace a mapped footprint and seven extend one by taking the union. Polygons are identified by the source UUID and revision year. The data file records the station, platform level, operation and signatures of the original outlines reviewed for overlap. Source coordinates were converted from LV95 (EPSG:2056) to longitude and latitude (EPSG:4326) before projection into each station's local frame. [Source release](https://data.geo.admin.ch/api/stac/v1/collections/ch.swisstopo.swisstlm3d/items/swisstlm3d_2026-02) · [Reviewed features](../../tools/station3d_data/platform-outlines.geojson)

For this snapshot, a candidate had to lie within 4 m of a boarding position, follow a mapped railway, and bring at least six previously discrepant kerb samples within 1.5 m. The review checked the mapped floor, tracks crossing the proposed platform, overlap with existing footprints and regressions on previously close kerb samples. At Rietheim the adjacent short bridge joins the same track at both ends. The model now carries the track across it at platform level. SWISSIMAGE aerial imagery was also inspected. Coverage under roofs and differences in observation dates limit visual checks. [SWISSIMAGE](https://www.swisstopo.admin.ch/en/orthoimage-swissimage-10)

Twenty-five stations retain their original outlines. At Lancy-Bachet, for example, 458 samples from the two local kerbs have a p95 of 0.25 m against the existing geometry. A third group under the same SBB station name falls beside Genève-Stade. All three groups remain in the published comparison. At Niederried, the proposed alternative does not follow the railway in the current layout. At Oberried am Brienzersee, one missing footprint was added, while another candidate intersected mapped track.

## Repeating the comparison

Use the matching OSM feature cache, SBB kerb CSV, ATLAS catalogue and border extracts for both builds. Run the nationwide layout build normally, then repeat the same command with `--baseline-output baseline-layouts` to regenerate the earlier geometry in a separate directory. The paired audit needs NumPy in addition to the builder's dependencies. It checks the population and flags any station worsening by more than 1 cm or crossing above 5 m. [Nationwide build instructions](../../docs/station3d-solid.md#rebuilding-the-nationwide-layouts)

```sh
python tools/audit_station_platforms.py --kerbs kerbs.csv --cache station-features.json --baseline baseline-layouts
```

## Results for the original 59 stations

| UIC | Station | Kerb points | Before (m) | After (m) |
| --- | --- | ---: | ---: | ---: |
| 8504404 | Aarberg | 120 | 37.38 | 0.06 |
| 8501107 | Arnex | 320 | 10.78 | 10.78 |
| 8507092 | Belp Steinbach | 223 | 22.40 | 22.40 |
| 8500128 | Boncourt | 247 | 10.70 | 10.70 |
| 8508306 | Brienzwiler | 248 | 10.05 | 10.05 |
| 8507287 | Burgholz | 143 | 38.27 | 0.20 |
| 8504234 | Chambrelien | 311 | 13.35 | 13.35 |
| 8504123 | Corcelles-Nord | 163 | 65.01 | 65.01 |
| 8504232 | Corcelles-Peseux | 157 | 7.73 | 0.25 |
| 8508304 | Ebligen | 124 | 37.34 | 0.47 |
| 8504132 | Estavayer-le-Lac | 160 | 79.82 | 79.82 |
| 8504127 | Faoug | 163 | 37.22 | 37.22 |
| 8503109 | Feldbach | 639 | 8.02 | 0.21 |
| 8509413 | Flums | 641 | 20.32 | 0.25 |
| 8500027 | Gelterkinden | 865 | 7.99 | 0.34 |
| 8507474 | Goppenstein | 436 | 8.03 | 0.78 |
| 8504122 | Granges-Marnand | 156 | 67.30 | 67.30 |
| 8508253 | Heimberg | 216 | 7.06 | 0.33 |
| 8502211 | Hendschiken | 656 | 7.52 | 0.71 |
| 8504141 | Henniez | 162 | 40.45 | 40.45 |
| 8506290 | Herisau | 524 | 8.74 | 8.74 |
| 8508003 | Hindelbank | 445 | 15.97 | 0.14 |
| 8500263 | Im Holz | 108 | 20.33 | 0.29 |
| 8503120 | Jona | 636 | 59.51 | 1.49 |
| 8504402 | Kallnach | 115 | 8.63 | 8.63 |
| 8503117 | Kaltbrunn | 316 | 9.21 | 0.36 |
| 8507475 | Kandersteg | 443 | 9.44 | 0.34 |
| 8516176 | Klingnau | 219 | 17.90 | 0.61 |
| 8516351 | Kriens Mattenhof | 376 | 19.56 | 0.27 |
| 8517142 | Lancy-Bachet | 815 | 378.55 | 378.55 |
| 8504316 | Le Locle | 278 | 15.00 | 13.35 |
| 8500201 | Lengnau BE | 220 | 7.87 | 7.87 |
| 8501122 | Lutry | 321 | 8.29 | 0.29 |
| 8508219 | Luzern Littau | 450 | 102.19 | 102.19 |
| 8505217 | Mezzovico | 441 | 22.27 | 22.27 |
| 8501037 | Morges | 1779 | 6.72 | 3.52 |
| 8502215 | Muri AG | 617 | 12.34 | 12.34 |
| 8504128 | Murten/Morat | 784 | 7.62 | 3.62 |
| 8508384 | Niederrickenbach Station | 191 | 30.29 | 30.29 |
| 8508302 | Niederried | 189 | 70.74 | 70.74 |
| 8508303 | Oberried am Brienzersee | 375 | 47.25 | 8.32 |
| 8504117 | Oberwangen | 436 | 34.09 | 0.19 |
| 8500217 | Olten Hammer | 166 | 67.93 | 67.93 |
| 8503340 | Opfikon | 646 | 53.05 | 1.39 |
| 8507002 | Ostermundigen | 411 | 20.72 | 20.72 |
| 8500200 | Pieterlen | 220 | 11.19 | 11.19 |
| 8503410 | Rietheim | 129 | 10.26 | 0.29 |
| 8501304 | Roche VD | 322 | 8.22 | 8.22 |
| 8515997 | Root D4 | 295 | 7.10 | 0.25 |
| 8503286 | Samstagern | 505 | 7.96 | 0.37 |
| 8504102 | Schmitten FR | 459 | 7.97 | 7.97 |
| 8504304 | Sonceboz-Sombeval | 480 | 8.33 | 3.34 |
| 8506312 | Staad SG | 342 | 7.86 | 0.34 |
| 8508391 | Stans | 317 | 36.05 | 36.05 |
| 8506136 | Steckborn | 130 | 20.04 | 0.07 |
| 8506217 | Sulgen | 768 | 7.83 | 0.50 |
| 8503105 | Uetikon | 905 | 7.95 | 0.32 |
| 8507007 | Wichtrach | 435 | 37.18 | 0.11 |
| 8504410 | Zollikofen | 810 | 11.99 | 0.22 |
