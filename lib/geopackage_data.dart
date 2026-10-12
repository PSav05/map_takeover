import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:map_takeover/offline_map_search.dart';
import 'package:sqlite3/sqlite3.dart';

class GeoPackageLayer {
  const GeoPackageLayer({
    required this.tableName,
    required this.geometryColumn,
    required this.geometryType,
    required this.bounds,
    required this.columns,
  });

  final String tableName;
  final String geometryColumn;
  final String geometryType;
  final LatLngBounds? bounds;
  final List<String> columns;

  String get featureClass => tableName
      .replaceFirst(RegExp(r'^gis_osm_'), '')
      .replaceAll(RegExp(r'_(a_)?free$'), '')
      .replaceAll('_', ' ');

  List<String> get classColumns {
    const candidates = [
      'fclass',
      'class',
      'aerialway',
      'aeroway',
      'amenity',
      'barrier',
      'boundary',
      'building',
      'club',
      'craft',
      'emergency',
      'geological',
      'healthcare',
      'highway',
      'historic',
      'landuse',
      'leisure',
      'man_made',
      'military',
      'office',
      'place',
      'power',
      'public_transport',
      'railway',
      'route',
      'shop',
      'sport',
      'tourism',
      'water',
      'waterway',
    ];
    return [
      for (final candidate in candidates)
        for (final column in columns)
          if (column.toLowerCase() == candidate) column,
    ];
  }
}

class GeoPackageMapFilter {
  GeoPackageMapFilter({
    required Set<String> selectedLayers,
    Map<String, Set<String>> selectedFeatureClasses = const {},
  }) : selectedLayers = Set.unmodifiable(selectedLayers),
       selectedFeatureClasses = Map.unmodifiable({
         for (final entry in selectedFeatureClasses.entries)
           entry.key: Set<String>.unmodifiable(entry.value),
       });

  factory GeoPackageMapFilter.all(Iterable<GeoPackageLayer> layers) =>
      GeoPackageMapFilter(
        selectedLayers: {for (final layer in layers) layer.tableName},
      );

  final Set<String> selectedLayers;
  final Map<String, Set<String>> selectedFeatureClasses;

  GeoPackageMapFilter copyWith({
    Set<String>? selectedLayers,
    Map<String, Set<String>>? selectedFeatureClasses,
  }) => GeoPackageMapFilter(
    selectedLayers: selectedLayers ?? this.selectedLayers,
    selectedFeatureClasses:
        selectedFeatureClasses ?? this.selectedFeatureClasses,
  );
}

class GeoPackageOverlayPreset {
  const GeoPackageOverlayPreset({
    required this.name,
    required this.mapSignature,
    required this.filter,
  });

  final String name;
  final String mapSignature;
  final GeoPackageMapFilter filter;

  Map<String, Object?> toJson() => {
    'name': name,
    'mapSignature': mapSignature,
    'selectedLayers': filter.selectedLayers.toList()..sort(),
    'selectedFeatureClasses': {
      for (final entry in filter.selectedFeatureClasses.entries)
        entry.key: entry.value.toList()..sort(),
    },
  };

  factory GeoPackageOverlayPreset.fromJson(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('A saved overlay preset is not an object.');
    }
    final name = value['name'];
    final mapSignature = value['mapSignature'];
    final layers = value['selectedLayers'];
    final classes = value['selectedFeatureClasses'];
    if (name is! String ||
        name.trim().isEmpty ||
        mapSignature is! String ||
        mapSignature.isEmpty ||
        layers is! List ||
        !layers.every((layer) => layer is String) ||
        classes is! Map<String, dynamic>) {
      throw const FormatException('A saved overlay preset is invalid.');
    }
    final selectedClasses = <String, Set<String>>{};
    for (final entry in classes.entries) {
      final values = entry.value;
      if (entry.key.isEmpty ||
          values is! List ||
          !values.every((featureClass) => featureClass is String)) {
        throw const FormatException('A saved overlay preset is invalid.');
      }
      selectedClasses[entry.key] = values.cast<String>().toSet();
    }
    return GeoPackageOverlayPreset(
      name: name.trim(),
      mapSignature: mapSignature,
      filter: GeoPackageMapFilter(
        selectedLayers: layers.cast<String>().toSet(),
        selectedFeatureClasses: selectedClasses,
      ),
    );
  }
}

class GeoPackageCatalog {
  const GeoPackageCatalog({
    required this.path,
    required this.indexPath,
    required this.layers,
    required this.bounds,
    required this.fileSignature,
  });

  final String path;
  final String indexPath;
  final List<GeoPackageLayer> layers;
  final LatLngBounds? bounds;
  final String fileSignature;
}

class GeoPackageFeature {
  const GeoPackageFeature({
    required this.layerName,
    required this.featureClass,
    required this.name,
    required this.geometryType,
    required this.points,
    required this.lines,
    required this.polygons,
  });

  final String layerName;
  final String featureClass;
  final String name;
  final int geometryType;
  final List<LatLng> points;
  final List<List<LatLng>> lines;
  final List<List<List<LatLng>>> polygons;
}

Future<GeoPackageCatalog> openGeoPackage(String path) =>
    Isolate.run(() => _readGeoPackageCatalog(path));

Future<Map<String, List<String>>> loadGeoPackageFilterOptions(
  GeoPackageCatalog catalog,
) => Isolate.run(() => _loadGeoPackageFilterOptions(catalog));

Future<void> prepareGeoPackageIndex(GeoPackageCatalog catalog) =>
    Isolate.run(() => _prepareGeoPackageIndex(catalog));

Future<List<GeoPackageFeature>> loadGeoPackageFeatures({
  required GeoPackageCatalog catalog,
  required LatLngBounds bounds,
  required int zoom,
  required GeoPackageMapFilter filter,
}) => Isolate.run(() => _loadGeoPackageFeatures(catalog, bounds, zoom, filter));

Future<List<OfflineSearchResult>> searchGeoPackage({
  required GeoPackageCatalog catalog,
  required String query,
  required GeoPackageMapFilter filter,
}) => Isolate.run(() => _searchGeoPackage(catalog, query, filter));

GeoPackageCatalog _readGeoPackageCatalog(String path) {
  final stat = File(path).statSync();
  if (stat.type != FileSystemEntityType.file) {
    throw FormatException('No GeoPackage exists at $path.');
  }
  final database = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final contents = database.select(
      "SELECT table_name, min_x, min_y, max_x, max_y "
      "FROM gpkg_contents WHERE data_type = 'features'",
    );
    if (contents.isEmpty) {
      throw const FormatException(
        'This GeoPackage has no vector feature layers.',
      );
    }
    final geometryRows = database.select(
      'SELECT table_name, column_name, geometry_type_name, srs_id '
      'FROM gpkg_geometry_columns',
    );
    final geometries = {
      for (final row in geometryRows) row['table_name'] as String: row,
    };
    final layers = <GeoPackageLayer>[];
    final allBounds = <LatLngBounds>[];
    for (final row in contents) {
      final tableName = row['table_name'] as String;
      _validateIdentifier(tableName);
      final geometry = geometries[tableName];
      if (geometry == null) continue;
      final srsId = geometry['srs_id'] as int;
      if (!_isWgs84(database, srsId)) {
        throw FormatException(
          'Layer "$tableName" uses unsupported CRS $srsId. '
          'Currently, GeoPackage layers must use WGS 84 / CRS84.',
        );
      }

      final geometryColumn = geometry['column_name'] as String;
      _validateIdentifier(geometryColumn);
      final columns = database
          .select('PRAGMA table_info(${_quoteIdentifier(tableName)})')
          .map((column) => column['name'] as String)
          .toList();
      if (!columns.contains('fid') || !columns.contains(geometryColumn)) {
        throw FormatException(
          'Layer "$tableName" is missing a GeoPackage feature ID or geometry column.',
        );
      }
      final west = row['min_x'] as num?;
      final south = row['min_y'] as num?;
      final east = row['max_x'] as num?;
      final north = row['max_y'] as num?;
      final layerBounds =
          west == null || south == null || east == null || north == null
          ? null
          : LatLngBounds(
              LatLng(south.toDouble(), west.toDouble()),
              LatLng(north.toDouble(), east.toDouble()),
            );
      if (layerBounds != null) allBounds.add(layerBounds);
      layers.add(
        GeoPackageLayer(
          tableName: tableName,
          geometryColumn: geometryColumn,
          geometryType: geometry['geometry_type_name'] as String,
          bounds: layerBounds,
          columns: columns,
        ),
      );
    }
    if (layers.isEmpty) {
      throw const FormatException(
        'No supported WGS 84 vector feature layers were found in this GeoPackage.',
      );
    }
    final indexFilePath = '$path.spatial.sqlite';
    return GeoPackageCatalog(
      path: path,
      indexPath: indexFilePath,
      layers: layers,
      bounds: allBounds.isEmpty ? null : _combinedBounds(allBounds),
      fileSignature:
          'overlay-v3:${stat.size}:'
          '${stat.modified.millisecondsSinceEpoch}:${layers.length}',
    );
  } finally {
    database.close();
  }
}

bool _isWgs84(Database database, int srsId) {
  final rows = database.select(
    'SELECT organization, organization_coordsys_id, srs_name, definition '
    'FROM gpkg_spatial_ref_sys WHERE srs_id = ?',
    [srsId],
  );
  if (rows.isEmpty) return false;
  final row = rows.first;
  final organization = (row['organization'] as String? ?? '').toUpperCase();
  final code = row['organization_coordsys_id'] as int?;
  final name = (row['srs_name'] as String? ?? '').toLowerCase();
  final definition = (row['definition'] as String? ?? '').toUpperCase();
  return (organization == 'EPSG' && code == 4326) ||
      name.contains('crs84') ||
      (name.contains('wgs 84') && definition.contains('LONGITUDE'));
}

LatLngBounds _combinedBounds(List<LatLngBounds> bounds) {
  var west = bounds.first.west;
  var south = bounds.first.south;
  var east = bounds.first.east;
  var north = bounds.first.north;
  for (final bound in bounds.skip(1)) {
    west = math.min(west, bound.west);
    south = math.min(south, bound.south);
    east = math.max(east, bound.east);
    north = math.max(north, bound.north);
  }
  return LatLngBounds(LatLng(south, west), LatLng(north, east));
}

void _prepareGeoPackageIndex(GeoPackageCatalog catalog) {
  final target = File(catalog.indexPath);
  if (target.existsSync() &&
      _hasValidIndex(catalog.indexPath, catalog.fileSignature)) {
    return;
  }

  final stagingPath = '${catalog.indexPath}.building';
  final staging = File(stagingPath);
  if (staging.existsSync()) staging.deleteSync();
  final source = sqlite3.open(catalog.path, mode: OpenMode.readOnly);
  final index = sqlite3.open(stagingPath);
  try {
    index.execute('PRAGMA journal_mode = OFF');
    index.execute('PRAGMA synchronous = OFF');
    index.execute('PRAGMA temp_store = MEMORY');
    index.execute(
      'CREATE TABLE index_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    index.execute(
      'CREATE VIRTUAL TABLE feature_search USING fts5('
      'layer UNINDEXED, feature_id UNINDEXED, name, detail, search_text, '
      'feature_class UNINDEXED)',
    );
    index.execute(
      'CREATE TABLE feature_classes ('
      'layer TEXT NOT NULL, feature_class TEXT NOT NULL, '
      'PRIMARY KEY (layer, feature_class))',
    );
    index.execute('BEGIN');

    final insertSearch = index.prepare(
      'INSERT INTO feature_search '
      '(layer, feature_id, name, detail, search_text, feature_class) '
      'VALUES (?, ?, ?, ?, ?, ?)',
    );
    final insertFeatureClass = index.prepare(
      'INSERT OR IGNORE INTO feature_classes (layer, feature_class) '
      'VALUES (?, ?)',
    );
    try {
      for (final layer in catalog.layers) {
        final rtreeName = _rtreeName(layer);
        index.execute(
          'CREATE VIRTUAL TABLE ${_quoteIdentifier(rtreeName)} '
          'USING rtree(id, min_x, max_x, min_y, max_y)',
        );
        final insertBounds = index.prepare(
          'INSERT INTO ${_quoteIdentifier(rtreeName)} '
          '(id, min_x, max_x, min_y, max_y) VALUES (?, ?, ?, ?, ?)',
        );
        final searchableColumns = layer.columns
            .where(
              (column) =>
                  column != layer.geometryColumn &&
                  column != 'fid' &&
                  column != 'osm_id',
            )
            .toList();
        final selectColumns = <String>{
          'fid',
          layer.geometryColumn,
          ...searchableColumns,
        }.map(_quoteIdentifier).join(', ');
        final statement = source.prepare(
          'SELECT $selectColumns FROM ${_quoteIdentifier(layer.tableName)}',
        );
        try {
          final cursor = statement.selectCursor();
          while (cursor.moveNext()) {
            final row = cursor.current;
            final id = row['fid'];
            final geometry = row[layer.geometryColumn];
            if (id is! int || geometry is! Uint8List) continue;
            final envelope = _geoPackageEnvelope(geometry);
            if (envelope != null) {
              insertBounds.execute([
                id,
                envelope.$1,
                envelope.$2,
                envelope.$3,
                envelope.$4,
              ]);
            }

            final attributes = <String, String>{};
            for (final column in searchableColumns) {
              final value = row[column];
              if (value != null && '$value'.trim().isNotEmpty) {
                attributes[column.toLowerCase()] = '$value'.trim();
              }
            }
            final name = _attribute(attributes, const ['name']);
            final featureClass = _attribute(
              attributes,
              layer.classColumns.map((column) => column.toLowerCase()).toList(),
            );
            final normalizedFeatureClass = featureClass?.toLowerCase();
            if (normalizedFeatureClass != null) {
              insertFeatureClass.execute([
                layer.tableName,
                normalizedFeatureClass,
              ]);
            }
            final text = attributes.values.join(' ');
            if (text.isNotEmpty) {
              insertSearch.execute([
                layer.tableName,
                id,
                name ?? '',
                featureClass ?? layer.featureClass,
                text,
                normalizedFeatureClass ?? '',
              ]);
            }
          }
        } finally {
          statement.close();
          insertBounds.close();
        }
      }
      insertSearch.close();
      insertFeatureClass.close();
    } catch (_) {
      insertSearch.close();
      insertFeatureClass.close();
      rethrow;
    }
    index.execute('INSERT INTO index_metadata (key, value) VALUES (?, ?)', [
      'signature',
      catalog.fileSignature,
    ]);
    index.execute('COMMIT');
    index.close();
    source.close();
    if (target.existsSync()) target.deleteSync();
    staging.renameSync(catalog.indexPath);
  } catch (_) {
    index.close();
    source.close();
    if (staging.existsSync()) staging.deleteSync();
    rethrow;
  }
}

Map<String, List<String>> _loadGeoPackageFilterOptions(
  GeoPackageCatalog catalog,
) {
  final database = sqlite3.open(catalog.indexPath, mode: OpenMode.readOnly);
  try {
    final rows = database.select(
      'SELECT layer, feature_class FROM feature_classes '
      'ORDER BY layer, feature_class',
    );
    final options = <String, List<String>>{};
    for (final row in rows) {
      final layer = row['layer'] as String;
      (options[layer] ??= []).add(row['feature_class'] as String);
    }
    return options;
  } finally {
    database.close();
  }
}

bool _hasValidIndex(String path, String signature) {
  try {
    final database = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      final rows = database.select(
        'SELECT value FROM index_metadata WHERE key = ?',
        ['signature'],
      );
      return rows.isNotEmpty && rows.first['value'] == signature;
    } finally {
      database.close();
    }
  } on SqliteException {
    return false;
  }
}

List<GeoPackageFeature> _loadGeoPackageFeatures(
  GeoPackageCatalog catalog,
  LatLngBounds bounds,
  int zoom,
  GeoPackageMapFilter filter,
) {
  final source = sqlite3.open(catalog.path, mode: OpenMode.readOnly);
  try {
    source.execute('ATTACH DATABASE ? AS spatial_index', [catalog.indexPath]);
    final features = <GeoPackageFeature>[];
    final viewport = (bounds.west, bounds.east, bounds.south, bounds.north);
    final selectedLayers = catalog.layers
        .where(
          (layer) =>
              filter.selectedLayers.contains(layer.tableName) &&
              !(filter.selectedFeatureClasses[layer.tableName]?.isEmpty ??
                  false),
        )
        .toList();
    if (selectedLayers.isEmpty) return const [];
    final totalLimit = zoom < 8
        ? 900
        : zoom < 12
        ? 1800
        : 2400;
    final limit = math.max(20, totalLimit ~/ selectedLayers.length);
    for (final layer in selectedLayers) {
      final table = _quoteIdentifier(layer.tableName);
      final geom = _quoteIdentifier(layer.geometryColumn);
      final indexName =
          '${_quoteIdentifier('spatial_index')}.'
          '${_quoteIdentifier(_rtreeName(layer))}';
      final columns = layer.columns;
      String selectAttribute(String name) =>
          columns.contains(name) ? 'f.${_quoteIdentifier(name)}' : "''";
      final classColumns = layer.classColumns;
      final selectedClasses = classColumns.isEmpty
          ? null
          : filter.selectedFeatureClasses[layer.tableName];
      final classExpression = classColumns.isEmpty
          ? "''"
          : classColumns.length == 1
          ? "NULLIF(lower(f.${_quoteIdentifier(classColumns.single)}), '')"
          : 'COALESCE(${classColumns.map((column) => "NULLIF(lower(f.${_quoteIdentifier(column)}), '')").join(', ')})';
      final classFilter = selectedClasses == null || classColumns.isEmpty
          ? ''
          : 'AND $classExpression IN '
                '(${List.filled(selectedClasses.length, '?').join(', ')}) ';
      final statement = source.prepare(
        'SELECT f.$geom AS geometry, ${selectAttribute('name')} AS name, '
        '$classExpression AS fclass '
        'FROM $table AS f JOIN $indexName AS r ON f.fid = r.id '
        'WHERE r.min_x <= ? AND r.max_x >= ? '
        'AND r.min_y <= ? AND r.max_y >= ? '
        '$classFilter LIMIT ?',
      );
      try {
        final parameters = <Object?>[
          viewport.$2,
          viewport.$1,
          viewport.$4,
          viewport.$3,
          ...?selectedClasses,
          limit,
        ];
        final cursor = statement.selectCursor(parameters);
        while (cursor.moveNext()) {
          final row = cursor.current;
          final name = row['name'] as String? ?? '';
          final featureClass = row['fclass'] as String? ?? '';
          final geometry = row['geometry'];
          if (geometry is! Uint8List) continue;
          final decoded = _decodeGeoPackageGeometry(geometry);
          if (decoded == null) continue;
          features.add(
            GeoPackageFeature(
              layerName: layer.tableName,
              featureClass: featureClass,
              name: name,
              geometryType: decoded.type,
              points: decoded.points,
              lines: decoded.lines,
              polygons: decoded.polygons,
            ),
          );
        }
      } finally {
        statement.close();
      }
    }
    return features;
  } finally {
    source.close();
  }
}

Future<List<OfflineSearchResult>> _searchGeoPackage(
  GeoPackageCatalog catalog,
  String query,
  GeoPackageMapFilter filter,
) async {
  final tokens = query
      .trim()
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .map((token) => '"${token.replaceAll('"', '""')}"*')
      .join(' AND ');
  if (tokens.isEmpty) return const [];
  final selectedLayers = catalog.layers
      .map((layer) => layer.tableName)
      .where(
        (table) =>
            filter.selectedLayers.contains(table) &&
            !(filter.selectedFeatureClasses[table]?.isEmpty ?? false),
      )
      .toList();
  if (selectedLayers.isEmpty) return const [];

  final classClauses = <String>[];
  final parameters = <Object?>[tokens, ...selectedLayers];
  for (final table in selectedLayers) {
    final classes = filter.selectedFeatureClasses[table];
    if (classes == null) continue;
    classClauses.add(
      'AND (layer <> ? OR feature_class IN '
      '(${List.filled(classes.length, '?').join(', ')})) ',
    );
    parameters
      ..add(table)
      ..addAll(classes);
  }

  final source = sqlite3.open(catalog.path, mode: OpenMode.readOnly);
  try {
    source.execute('ATTACH DATABASE ? AS spatial_index', [catalog.indexPath]);
    final rows = source.select(
      'SELECT layer, feature_id, name, detail FROM '
      'spatial_index.feature_search WHERE feature_search MATCH ? '
      'AND layer IN (${List.filled(selectedLayers.length, '?').join(', ')}) '
      '${classClauses.join()}'
      'ORDER BY rank LIMIT 50',
      parameters,
    );
    final layerLookup = {
      for (final layer in catalog.layers) layer.tableName: layer,
    };
    final results = <OfflineSearchResult>[];
    for (final row in rows) {
      final layerName = row['layer'] as String;
      final layer = layerLookup[layerName];
      if (layer == null) continue;
      final fid = row['feature_id'];
      final record = source.select(
        'SELECT ${_quoteIdentifier(layer.geometryColumn)} AS geometry '
        'FROM ${_quoteIdentifier(layer.tableName)} WHERE fid = ? LIMIT 1',
        [fid],
      );
      if (record.isEmpty || record.first['geometry'] is! Uint8List) continue;
      final decoded = _decodeGeoPackageGeometry(
        record.first['geometry'] as Uint8List,
      );
      final location = decoded?.center;
      if (location == null) continue;
      results.add(
        OfflineSearchResult(
          name: (row['name'] as String).trim().isEmpty
              ? (row['detail'] as String)
              : (row['name'] as String),
          detail: '${row['detail']} · ${layer.featureClass}',
          location: location,
        ),
      );
    }
    return results;
  } finally {
    source.close();
  }
}

String? _attribute(Map<String, String> values, List<String> names) {
  for (final name in names) {
    final value = values[name];
    if (value != null && value.isNotEmpty) return value;
  }
  return null;
}

String _rtreeName(GeoPackageLayer layer) =>
    'rtree_${layer.tableName}_${layer.geometryColumn}';

String _quoteIdentifier(String value) {
  _validateIdentifier(value);
  return '"$value"';
}

void _validateIdentifier(String value) {
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(value)) {
    throw FormatException('Unsafe GeoPackage identifier: $value');
  }
}

(double, double, double, double)? _geoPackageEnvelope(Uint8List blob) {
  if (blob.length < 8 || blob[0] != 0x47 || blob[1] != 0x50) {
    throw const FormatException('Feature has an invalid GeoPackage geometry.');
  }
  final flags = blob[3];
  final envelopeType = (flags >> 1) & 7;
  final envelopeBytes = switch (envelopeType) {
    0 => 0,
    1 => 32,
    2 || 3 => 48,
    4 => 64,
    _ => throw const FormatException('Unsupported GeoPackage envelope.'),
  };
  if (blob.length < 8 + envelopeBytes) {
    throw const FormatException('Truncated GeoPackage geometry envelope.');
  }
  if (envelopeType == 0) return _wkbBounds(blob, 8);
  final littleEndian = flags & 1 == 1;
  final data = ByteData.sublistView(blob);
  double read(int index) =>
      data.getFloat64(8 + index * 8, littleEndian ? Endian.little : Endian.big);
  return (read(0), read(1), read(2), read(3));
}

(double, double, double, double)? _wkbBounds(Uint8List blob, int offset) {
  final geometry = _decodeWkb(blob, offset);
  final points = <LatLng>[
    ...geometry.points,
    for (final line in geometry.lines) ...line,
    for (final polygon in geometry.polygons)
      for (final ring in polygon) ...ring,
  ];
  if (points.isEmpty) return null;
  return (
    points.map((point) => point.longitude).reduce(math.min),
    points.map((point) => point.longitude).reduce(math.max),
    points.map((point) => point.latitude).reduce(math.min),
    points.map((point) => point.latitude).reduce(math.max),
  );
}

_DecodedGeometry? _decodeGeoPackageGeometry(Uint8List blob) {
  if (blob.length < 8 || blob[0] != 0x47 || blob[1] != 0x50) {
    throw const FormatException('Feature has an invalid GeoPackage geometry.');
  }
  final flags = blob[3];
  final envelopeType = (flags >> 1) & 7;
  final envelopeBytes = switch (envelopeType) {
    0 => 0,
    1 => 32,
    2 || 3 => 48,
    4 => 64,
    _ => throw const FormatException('Unsupported GeoPackage envelope.'),
  };
  if (blob.length <= 8 + envelopeBytes) return null;
  return _decodeWkb(blob, 8 + envelopeBytes);
}

_DecodedGeometry _decodeWkb(Uint8List data, int offset) {
  final reader = _WkbReader(data, offset);
  return reader.geometry();
}

class _DecodedGeometry {
  const _DecodedGeometry({
    required this.type,
    this.points = const [],
    this.lines = const [],
    this.polygons = const [],
  });

  final int type;
  final List<LatLng> points;
  final List<List<LatLng>> lines;
  final List<List<List<LatLng>>> polygons;

  LatLng? get center {
    final allPoints = <LatLng>[
      ...points,
      for (final line in lines) ...line,
      for (final polygon in polygons)
        if (polygon.isNotEmpty) ...polygon.first,
    ];
    if (allPoints.isEmpty) return null;
    return LatLng(
      allPoints.map((point) => point.latitude).reduce((a, b) => a + b) /
          allPoints.length,
      allPoints.map((point) => point.longitude).reduce((a, b) => a + b) /
          allPoints.length,
    );
  }
}

class _WkbReader {
  _WkbReader(this.data, this.offset);

  final Uint8List data;
  int offset;

  _DecodedGeometry geometry() {
    _ensure(5);
    final littleEndian = data[offset++] == 1;
    final byteData = ByteData.sublistView(data);
    final rawType = byteData.getUint32(
      offset,
      littleEndian ? Endian.little : Endian.big,
    );
    offset += 4;
    final type = rawType % 1000;
    final dimension = rawType ~/ 1000;
    final ordinates = dimension == 0
        ? 2
        : dimension == 1
        ? 3
        : 4;

    switch (type) {
      case 1:
        return _DecodedGeometry(
          type: 1,
          points: [_coordinate(littleEndian, byteData, ordinates)],
        );
      case 2:
        return _DecodedGeometry(
          type: 2,
          lines: [_coordinates(littleEndian, byteData, ordinates)],
        );
      case 3:
        final ringCount = _count(littleEndian, byteData);
        return _DecodedGeometry(
          type: 3,
          polygons: [
            [
              for (var i = 0; i < ringCount; i++)
                _coordinates(littleEndian, byteData, ordinates),
            ],
          ],
        );
      case 4:
      case 5:
      case 6:
      case 7:
        final count = _count(littleEndian, byteData);
        final children = <_DecodedGeometry>[
          for (var i = 0; i < count; i++) geometry(),
        ];
        return _DecodedGeometry(
          type: type,
          points: [for (final child in children) ...child.points],
          lines: [for (final child in children) ...child.lines],
          polygons: [for (final child in children) ...child.polygons],
        );
      default:
        throw FormatException('Unsupported GeoPackage geometry type: $type');
    }
  }

  int _count(bool littleEndian, ByteData data) {
    _ensure(4);
    final value = data.getUint32(
      offset,
      littleEndian ? Endian.little : Endian.big,
    );
    offset += 4;
    return value;
  }

  List<LatLng> _coordinates(bool littleEndian, ByteData data, int ordinates) {
    final count = _count(littleEndian, data);
    if (count > 100000) {
      throw const FormatException('Geometry contains too many coordinates.');
    }
    return [
      for (var i = 0; i < count; i++)
        _coordinate(littleEndian, data, ordinates),
    ];
  }

  LatLng _coordinate(bool littleEndian, ByteData data, int ordinates) {
    _ensure(ordinates * 8);
    final endian = littleEndian ? Endian.little : Endian.big;
    final longitude = data.getFloat64(offset, endian);
    final latitude = data.getFloat64(offset + 8, endian);
    offset += ordinates * 8;
    return LatLng(latitude, longitude);
  }

  void _ensure(int count) {
    if (count < 0 || offset + count > data.length) {
      throw const FormatException('Truncated GeoPackage WKB geometry.');
    }
  }
}
