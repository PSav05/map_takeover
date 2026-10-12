# Offline Maps

An Android-first Flutter app for viewing offline OpenStreetMap data from local
MBTiles vector tiles or vector GeoPackages. It includes GPS locating, a
distance scale ruler, offline search, light/dark map themes, and separate
credits. Import a `.mbtiles` or `.gpkg` file once; the saved map opens
automatically on later launches and renders without a network connection or
Mapbox token.

On a loaded map, long-press anywhere to copy latitude/longitude or MGRS
coordinates, optionally save a named marker with a description, or start a car
or bicycle route. Saved points are listed by name in the drawer; selecting one
centers the map and opens its coordinate details. Use the drawer's location controls
to tune the facing-direction line or opt in to enhanced,
network-assisted location (which may use mobile data). **Unload map** clears
the active map and its local search index; the original file can be imported
again later.

## Offline car and bicycle routing

Generate routing graphs on a computer rather than making the phone parse the
PBF. Install Flutter/Dart on the computer, get the app's dependencies from the
repository root with `flutter pub get`, then run:

```powershell
dart run tool/build_routing_bundle.dart `
  "C:\maps\finland-latest.osm.pbf" `
  "C:\maps\finland-routing.zip" `
  Finland
```

The tool builds reusable car and bicycle road graphs for the entire selected
PBF region and packages them in one ZIP. Building can take time and use
substantial memory, but it happens on the computer and only needs to be done
again when updating the OSM extract or app graph format. Copy the ZIP to the
phone, open the app drawer, choose **Import prebuilt routing data**, and select
it. After import, long-press a destination and choose **Route by car** or
**Route by bicycle**. The phone loads the prepared graph and calculates a route;
it does not parse the PBF or build a new road graph. The route is drawn on
either supported display-map format. Its bottom panel shows GPS-based
next-turn distance, route length, and current speed. Turn cues are inferred
from road geometry; street names and voice guidance are not currently
available.

Choose a regional extract that covers the intended trips. A whole-country graph
may be large and can still use substantial storage and memory on the phone;
smaller regions are a safer starting point. The routing graph is independent of
the display map and works without a network connection. Use **Remove routing
data** in the drawer to delete the installed car and bicycle graphs without
unloading the display map.

## Prepare the Finland map

`android/finland-261008.osm.pbf` is raw OpenStreetMap data, not a renderable map
or tile archive. Convert it on a desktop computer before transferring the
result to the phone. Planetiler's default OpenMapTiles profile produces the
vector tile layers used by the bundled style.

1. Install a 64-bit Java 22 or newer runtime. For example, Android Studio
   includes a Java runtime under `C:\Program Files\Android\Android Studio\jbr`.
   Open PowerShell in the project root and check `java -version`. If PowerShell
   is using an older Java installation, select Android Studio's runtime for
   this terminal:

   ```powershell
   $env:JAVA_HOME = 'C:\Program Files\Android\Android Studio\jbr'
   $env:Path = "$env:JAVA_HOME\bin;$env:Path"
   java -version
   ```

2. Download the latest standalone
   [`planetiler.jar`](https://github.com/onthegomap/planetiler/releases/latest/download/planetiler.jar)
   into your Downloads folder:

   ```powershell
   $planetiler = Join-Path $env:USERPROFILE 'Downloads\planetiler.jar'
   Invoke-WebRequest `
     -Uri 'https://github.com/onthegomap/planetiler/releases/latest/download/planetiler.jar' `
     -OutFile $planetiler
   java -jar $planetiler --help
   ```

3. Generate the MBTiles file from the project root:

   ```powershell
   java -Xmx4g -jar $planetiler `
     --osm-path=.\android\finland-261008.osm.pbf `
     --output=.\finland-261008.mbtiles
   ```

   `-Xmx4g` gives Java up to 4 GB of memory. Reduce this to `-Xmx2g` if
   your computer has only 8 GB of RAM; make sure Windows still has memory
   available while the conversion runs. Leave enough free disk space for the
   generated archive and Planetiler's temporary files.

4. Transfer `finland-261008.mbtiles` to your Android device using USB, for
   example, and place it in **Downloads**. The generated Finland archive is
   large (the supplied archive is about 1.28 GB).
5. Open the app, choose **Choose map file**, and select the archive from
   Downloads. The app imports the file and automatically reopens the saved map
   next time you launch it. The archive is not bundled into the APK, so the
   app download stays small.

   On Android, the app streams the selected document directly into its
   persistent map storage, without creating an extra file-picker cache copy.
   The app checks that the device has enough free internal storage for the map
   copy before importing it. Keep additional space available for a GeoPackage's
   spatial and search index. For the supplied 1.28 GB MBTiles archive, allow at
   least 1.3 GB free beyond the transferred file. Android emulators use a
   separate internal data partition; increase that partition's size if it is
   smaller than the emulator's advertised storage. RAM does not replace
   required storage. You can delete the original in Downloads after the map
   has loaded successfully.

## Use a GeoPackage

The app supports vector `.gpkg` files containing point, line, and polygon
feature tables in WGS 84 / CRS84 (EPSG:4326-compatible longitude/latitude).
Select the `.gpkg` file directly in the app. Zipped shapefiles (`.shp.zip`)
are not imported directly; convert them to a GeoPackage in a GIS application
such as QGIS, and reproject layers to WGS 84 if necessary.

On first import, the app builds a local sidecar SQLite index containing
spatial lookup and full-text search indexes. This can take time for a large
GeoPackage and requires additional free device storage; the progress message
indicates when the search index is being prepared. The index stays alongside
the imported map and is reused on later launches.

Open the side drawer's **Map overlays** section to choose individual
GeoPackage layers and feature categories. It covers the available point
features and map layers, including places and points of interest, roads and
railways, waterways, land use, natural features, and buildings. Categories
come from the imported data (including common OSM tag fields), so the choices
depend on what the GeoPackage contains. Overlay selections affect both the map
and offline search. Save a selection with a custom name to reuse it for that
map; saved presets remain available after restarting the app. The map's
**Map layers** chip is also a shortcut to the overlay selector.

MBTiles vector maps expose a separate **Filter** section in the drawer with a
toggle for each vector layer and individual class/subclass filters where the
archive schema provides them (for example road classes, POI types, land-cover
types, and boundary levels). The bundled style renders all 16 OpenMapTiles
layers in the supplied archive. Its `building` layer does not include a
building-type property, so the archive supports a buildings toggle but not
separate building types.
Offline search uses tile labels, including place names and visible
street/address detail. Address searches use the archive's most detailed tiles
within the current map view, regardless of the map's current zoom, and can pair
a house-number point with a nearby street label. The MBTiles filter drawer
groups options by layer and feature type, with short descriptions for each
layer and category.

## Run and test

```powershell
flutter pub get
flutter run
flutter test
flutter analyze
```

The bundled light and dark vector-tile styles use all source layers listed in
OpenMapTiles MBTiles metadata.
OpenStreetMap attribution is shown on the map.
