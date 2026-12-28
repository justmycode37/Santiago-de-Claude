# The roofs of the train stations

The surveyed roofs (swissBUILDINGS3D, © swisstopo) of the stations the Android app draws as glass on its tilted map
(`map/StationAssets.kt`): `index.json` lists the stations, `<station>.json` holds one station's roofs or a pack of
several. `tools/stations.mjs` puts them into the APK.

The website used them too, until its stations became swisstopo's buildings (commit `c2a63ddeb`). That commit also took
out the script that made them, `tools/build_station_exteriors.py`: to make them anew, take it from the commit before.
