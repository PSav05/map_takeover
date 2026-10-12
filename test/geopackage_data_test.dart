import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:map_takeover/geopackage_data.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('round-trips named overlay presets', () {
    final preset = GeoPackageOverlayPreset(
      name: 'Transport',
      mapSignature: 'map-v1',
      filter: GeoPackageMapFilter(
        selectedLayers: {'gis_osm_roads_free'},
        selectedFeatureClasses: {
          'gis_osm_roads_free': {'primary', 'residential'},
        },
      ),
    );

    final restored = GeoPackageOverlayPreset.fromJson(preset.toJson());

    expect(restored.name, 'Transport');
    expect(restored.mapSignature, 'map-v1');
    expect(restored.filter.selectedLayers, {'gis_osm_roads_free'});
    expect(
      restored.filter.selectedFeatureClasses['gis_osm_roads_free'],
      {'primary', 'residential'},
    );
  });

  test(
    'indexes, renders, filters, and searches GeoPackage layers offline',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'geopackage-test-',
      );
      final path = '${directory.path}\\fixture.gpkg';
      _createFixture(path);

      try {
        final catalog = await openGeoPackage(path);
        await prepareGeoPackageIndex(catalog);
        await prepareGeoPackageIndex(catalog);
        final options = await loadGeoPackageFilterOptions(catalog);
        expect(
          options['gis_osm_pois_free'],
          containsAll(['airport', 'cafe', 'hospital', 'monument', 'police']),
        );
        expect(
          options['gis_osm_roads_free'],
          containsAll(['primary', 'residential']),
        );

        final visible = await loadGeoPackageFeatures(
          catalog: catalog,
          bounds: LatLngBounds(const LatLng(60, 24), const LatLng(61, 26)),
          zoom: 12,
          filter: GeoPackageMapFilter.all(catalog.layers),
        );
        expect(
          visible.map((feature) => feature.name),
          containsAll(['Helsinki Monument', 'Cafe', 'Central Hospital']),
        );

        final landmarkFilter = GeoPackageMapFilter(
          selectedLayers: {'gis_osm_pois_free'},
          selectedFeatureClasses: {
            'gis_osm_pois_free': {'monument'},
          },
        );
        final categoryFiltered = await loadGeoPackageFeatures(
          catalog: catalog,
          bounds: LatLngBounds(const LatLng(60, 24), const LatLng(61, 26)),
          zoom: 12,
          filter: landmarkFilter,
        );
        expect(categoryFiltered.map((feature) => feature.name), [
          'Helsinki Monument',
        ]);

        final roadFilter = GeoPackageMapFilter(
          selectedLayers: {'gis_osm_roads_free'},
          selectedFeatureClasses: {
            'gis_osm_roads_free': {'primary'},
          },
        );
        final roadFeatures = await loadGeoPackageFeatures(
          catalog: catalog,
          bounds: LatLngBounds(const LatLng(60, 24), const LatLng(61, 26)),
          zoom: 12,
          filter: roadFilter,
        );
        expect(roadFeatures.map((feature) => feature.name), ['Main Road']);

        final buildingOnly = await loadGeoPackageFeatures(
          catalog: catalog,
          bounds: LatLngBounds(const LatLng(60, 24), const LatLng(61, 26)),
          zoom: 12,
          filter: GeoPackageMapFilter(
            selectedLayers: {'gis_osm_buildings_a_free'},
          ),
        );
        expect(buildingOnly.map((feature) => feature.name), ['Building']);

        final allSearch = await searchGeoPackage(
          catalog: catalog,
          query: 'Cafe',
          filter: GeoPackageMapFilter.all(catalog.layers),
        );
        expect(allSearch.single.name, 'Cafe');

        final essentialSearch = await searchGeoPackage(
          catalog: catalog,
          query: 'Cafe',
          filter: landmarkFilter,
        );
        expect(essentialSearch, isEmpty);

        final monumentSearch = await searchGeoPackage(
          catalog: catalog,
          query: 'Helsinki Monument',
          filter: landmarkFilter,
        );
        expect(monumentSearch.single.location.latitude, closeTo(60.17, 0.001));
        expect(monumentSearch.single.location.longitude, closeTo(24.94, 0.001));
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}

void _createFixture(String path) {
  final database = sqlite3.open(path);
  try {
    database.execute(
      'CREATE TABLE gpkg_spatial_ref_sys ('
      'srs_name TEXT, srs_id INTEGER PRIMARY KEY, organization TEXT, '
      'organization_coordsys_id INTEGER, definition TEXT, description TEXT)',
    );
    database.execute(
      'INSERT INTO gpkg_spatial_ref_sys VALUES (?, ?, ?, ?, ?, ?)',
      [
        'WGS 84 (CRS84)',
        100000,
        'NONE',
        100000,
        'GEOGCS["WGS 84", AXIS["Longitude", EAST], AXIS["Latitude", NORTH]]',
        '',
      ],
    );
    database.execute(
      'CREATE TABLE gpkg_contents ('
      'table_name TEXT, data_type TEXT, identifier TEXT, description TEXT, '
      'last_change TEXT, min_x REAL, min_y REAL, max_x REAL, max_y REAL, '
      'srs_id INTEGER)',
    );
    database.execute(
      "INSERT INTO gpkg_contents VALUES "
      "('gis_osm_pois_free', 'features', '', '', '', 24, 60, 26, 61, 100000)",
    );
    database.execute(
      "INSERT INTO gpkg_contents VALUES "
      "('gis_osm_buildings_a_free', 'features', '', '', '', "
      "24, 60, 26, 61, 100000)",
    );
    database.execute(
      "INSERT INTO gpkg_contents VALUES "
      "('gis_osm_roads_free', 'features', '', '', '', 24, 60, 26, 61, 100000)",
    );
    database.execute(
      'CREATE TABLE gpkg_geometry_columns ('
      'table_name TEXT, column_name TEXT, geometry_type_name TEXT, '
      'srs_id INTEGER, z TINYINT, m TINYINT)',
    );
    database.execute(
      "INSERT INTO gpkg_geometry_columns VALUES "
      "('gis_osm_pois_free', 'geom', 'POINT', 100000, 0, 0)",
    );
    database.execute(
      "INSERT INTO gpkg_geometry_columns VALUES "
      "('gis_osm_buildings_a_free', 'geom', 'POINT', 100000, 0, 0)",
    );
    database.execute(
      "INSERT INTO gpkg_geometry_columns VALUES "
      "('gis_osm_roads_free', 'geom', 'LINESTRING', 100000, 0, 0)",
    );
    database.execute(
      'CREATE TABLE gis_osm_pois_free ('
      'fid INTEGER PRIMARY KEY, geom BLOB, osm_id TEXT, code INTEGER, '
      'fclass TEXT, name TEXT)',
    );
    final insert = database.prepare(
      'INSERT INTO gis_osm_pois_free VALUES (?, ?, ?, ?, ?, ?)',
    );
    try {
      insert.execute([
        1,
        _pointGeometry(24.94, 60.17),
        'node/1',
        1,
        'monument',
        'Helsinki Monument',
      ]);
      insert.execute([
        2,
        _pointGeometry(24.95, 60.18),
        'node/2',
        2,
        'cafe',
        'Cafe',
      ]);
      insert.execute([
        3,
        _pointGeometry(24.96, 60.19),
        'node/3',
        3,
        'hospital',
        'Central Hospital',
      ]);
      insert.execute([
        4,
        _pointGeometry(24.97, 60.20),
        'node/4',
        4,
        'police',
        'Police Station',
      ]);
      insert.execute([
        5,
        _pointGeometry(24.98, 60.21),
        'node/5',
        5,
        'airport',
        'Airport',
      ]);
    } finally {
      insert.close();
    }
    database.execute(
      'CREATE TABLE gis_osm_buildings_a_free ('
      'fid INTEGER PRIMARY KEY, geom BLOB, fclass TEXT, name TEXT)',
    );
    database.execute(
      'INSERT INTO gis_osm_buildings_a_free VALUES (?, ?, ?, ?)',
      [1, _pointGeometry(24.96, 60.19), 'building', 'Building'],
    );
    database.execute(
      'CREATE TABLE gis_osm_roads_free ('
      'fid INTEGER PRIMARY KEY, geom BLOB, highway TEXT, name TEXT)',
    );
    final insertRoad = database.prepare(
      'INSERT INTO gis_osm_roads_free VALUES (?, ?, ?, ?)',
    );
    try {
      insertRoad.execute([
        1,
        _lineGeometry(24.94, 60.17, 24.95, 60.18),
        'primary',
        'Main Road',
      ]);
      insertRoad.execute([
        2,
        _lineGeometry(24.95, 60.18, 24.96, 60.19),
        'residential',
        'Side Street',
      ]);
    } finally {
      insertRoad.close();
    }
  } finally {
    database.close();
  }
}

Uint8List _pointGeometry(double longitude, double latitude) {
  final bytes = Uint8List(29);
  bytes[0] = 0x47;
  bytes[1] = 0x50;
  bytes[2] = 0;
  bytes[3] = 1;
  final data = ByteData.sublistView(bytes);
  data.setInt32(4, 100000, Endian.little);
  data.setUint8(8, 1);
  data.setUint32(9, 1, Endian.little);
  data.setFloat64(13, longitude, Endian.little);
  data.setFloat64(21, latitude, Endian.little);
  return bytes;
}

Uint8List _lineGeometry(
  double startLongitude,
  double startLatitude,
  double endLongitude,
  double endLatitude,
) {
  final bytes = Uint8List(49);
  bytes[0] = 0x47;
  bytes[1] = 0x50;
  bytes[2] = 0;
  bytes[3] = 1;
  final data = ByteData.sublistView(bytes);
  data.setInt32(4, 100000, Endian.little);
  data.setUint8(8, 1);
  data.setUint32(9, 2, Endian.little);
  data.setUint32(13, 2, Endian.little);
  data.setFloat64(17, startLongitude, Endian.little);
  data.setFloat64(25, startLatitude, Endian.little);
  data.setFloat64(33, endLongitude, Endian.little);
  data.setFloat64(41, endLatitude, Endian.little);
  return bytes;
}
