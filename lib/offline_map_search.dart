import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqlite3/sqlite3.dart';

class OfflineSearchResult {
  const OfflineSearchResult({
    required this.name,
    required this.detail,
    required this.location,
  });

  final String name;
  final String detail;
  final LatLng location;
}

Future<List<OfflineSearchResult>> searchOfflineMap({
  required String archivePath,
  required String query,
  required int maximumZoom,
  required LatLngBounds visibleBounds,
}) {
  return Isolate.run(
    () => _searchOfflineMap(archivePath, query, maximumZoom, visibleBounds),
  );
}

List<OfflineSearchResult> _searchOfflineMap(
  String archivePath,
  String query,
  int maximumZoom,
  LatLngBounds bounds,
) {
  final normalizedQuery = query.trim().toLowerCase();
  if (normalizedQuery.isEmpty) return const [];
  final queryTokens = normalizedQuery.split(RegExp(r'\s+'));
  final addressNumber = _addressNumber(queryTokens);
  final streetTokens = addressNumber == null
      ? const <String>[]
      : queryTokens.where((token) => token != addressNumber).toList();

  final database = sqlite3.open(archivePath, mode: OpenMode.readOnly);
  try {
    final detailZoom = maximumZoom >= 11 ? maximumZoom : -1;
    final tileRange = detailZoom < 0
        ? null
        : _tileRangeForBounds(bounds, detailZoom);
    final statement = database.prepare(
      'SELECT zoom_level, tile_column, tile_row, tile_data FROM tiles '
      'WHERE zoom_level <= 10 OR '
      '(zoom_level = ? AND tile_column BETWEEN ? AND ? '
      'AND tile_row BETWEEN ? AND ?)',
    );

    final results = <OfflineSearchResult>[];
    final seen = <String>{};
    final rows = statement.selectCursor([
      detailZoom,
      tileRange?.$1 ?? 0,
      tileRange?.$2 ?? -1,
      tileRange?.$3 ?? 0,
      tileRange?.$4 ?? -1,
    ]);
    try {
      while (rows.moveNext()) {
        final row = rows.current;
        final raw = row['tile_data'];
        if (raw is! Uint8List) continue;
        final tileBytes = _maybeGunzip(raw);
        final zoom = row['zoom_level'] as int;
        final x = row['tile_column'] as int;
        final tmsY = row['tile_row'] as int;
        final y = (1 << zoom) - 1 - tmsY;
        final tile = _decodeTile(tileBytes);
        for (final feature in tile) {
          final textValues = feature.properties.entries
              .where((entry) => entry.value is String)
              .map(
                (entry) => MapEntry(entry.key, (entry.value as String).trim()),
              )
              .where((entry) => entry.value.isNotEmpty)
              .toList();
          if (textValues.isEmpty && addressNumber == null) continue;

          final combined = textValues.map((entry) => entry.value).join(' ');
          final normalizedValues = combined.toLowerCase();
          final directMatch = queryTokens.every(normalizedValues.contains);

          final houseNumber = _property(feature.properties, const [
            'housenumber',
            'house_number',
            'addr:housenumber',
          ]);
          final street = _property(feature.properties, const [
            'street',
            'addr:street',
          ]);
          final name =
              _property(feature.properties, const [
                'name',
                'name:en',
                'name:fi',
                'name:sv',
              ]) ??
              (houseNumber == null
                  ? _property(feature.properties, const ['ref']) ??
                        textValues.first.value
                  : [street, houseNumber].whereType<String>().join(' '));
          if (name.isEmpty) continue;

          if (directMatch) {
            _addResult(
              results: results,
              seen: seen,
              name: name,
              detail: feature.layer == 'housenumber'
                  ? 'House number · $name'
                  : feature.layer.replaceAll('_', ' '),
              location: _featureLocation(feature, x, y, zoom),
            );
          }
          if (addressNumber == null ||
              feature.layer != 'housenumber' ||
              houseNumber?.toLowerCase() != addressNumber) {
            continue;
          }

          final houseLocation = _featureLocation(feature, x, y, zoom);
          final nearbyStreet =
              tile
                  .where(
                    (candidate) => candidate.layer == 'transportation_name',
                  )
                  .map(
                    (candidate) => (
                      feature: candidate,
                      name: _property(candidate.properties, const [
                        'name',
                        'name:fi',
                        'name:en',
                        'name:sv',
                        'name_en',
                        'name_sv',
                        'name_int',
                        'name:latin',
                      ]),
                    ),
                  )
                  .where((candidate) {
                    final candidateName = candidate.name?.toLowerCase();
                    if (candidateName == null ||
                        !streetTokens.every(candidateName.contains)) {
                      return false;
                    }
                    return _tileFeatureDistance(feature, candidate.feature) <=
                        0.08;
                  })
                  .toList()
                ..sort(
                  (a, b) => _tileFeatureDistance(
                    feature,
                    a.feature,
                  ).compareTo(_tileFeatureDistance(feature, b.feature)),
                );
          if (nearbyStreet.isNotEmpty) {
            final streetName = nearbyStreet.first.name!;
            _addResult(
              results: results,
              seen: seen,
              name: '$streetName $houseNumber',
              detail: 'Address',
              location: houseLocation,
            );
          }
        }
      }
    } finally {
      statement.close();
    }
    results.sort((a, b) {
      final aName = a.name.toLowerCase();
      final bName = b.name.toLowerCase();
      final aRank = aName == normalizedQuery
          ? 0
          : aName.startsWith(normalizedQuery)
          ? 1
          : 2;
      final bRank = bName == normalizedQuery
          ? 0
          : bName.startsWith(normalizedQuery)
          ? 1
          : 2;
      return aRank.compareTo(bRank);
    });
    return results.take(50).toList();
  } finally {
    database.close();
  }
}

String? _addressNumber(List<String> queryTokens) {
  for (final token in queryTokens) {
    if (RegExp(r'^\d+[a-z]?$').hasMatch(token)) return token;
  }
  return null;
}

LatLng _featureLocation(_SearchFeature feature, int x, int y, int zoom) =>
    LatLng(
      _tileYToLatitude(y + feature.y / feature.extent, zoom),
      ((x + feature.x / feature.extent) / (1 << zoom)) * 360 - 180,
    );

double _tileFeatureDistance(_SearchFeature first, _SearchFeature second) =>
    math.sqrt(
      math.pow(first.x / first.extent - second.x / second.extent, 2) +
          math.pow(first.y / first.extent - second.y / second.extent, 2),
    );

void _addResult({
  required List<OfflineSearchResult> results,
  required Set<String> seen,
  required String name,
  required String detail,
  required LatLng location,
}) {
  final key =
      '${name.toLowerCase()}|${location.latitude.toStringAsFixed(3)}|'
      '${location.longitude.toStringAsFixed(3)}';
  if (!seen.add(key)) return;
  results.add(
    OfflineSearchResult(name: name, detail: detail, location: location),
  );
}

String? _property(Map<String, Object?> properties, List<String> names) {
  for (final name in names) {
    final value = properties[name];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}

(int, int, int, int) _tileRangeForBounds(LatLngBounds bounds, int zoom) {
  final count = 1 << zoom;
  final xMin = (_longitudeToTileX(bounds.west, zoom)).clamp(0, count - 1);
  final xMax = (_longitudeToTileX(bounds.east, zoom)).clamp(0, count - 1);
  final yMin = (_latitudeToTileY(bounds.north, zoom)).clamp(0, count - 1);
  final yMax = (_latitudeToTileY(bounds.south, zoom)).clamp(0, count - 1);
  final tmsMinY = count - 1 - yMax;
  final tmsMaxY = count - 1 - yMin;
  return (xMin, xMax, tmsMinY, tmsMaxY);
}

int _longitudeToTileX(double longitude, int zoom) =>
    ((longitude + 180) / 360 * (1 << zoom)).floor();

int _latitudeToTileY(double latitude, int zoom) {
  final clamped = latitude.clamp(-85.05112878, 85.05112878);
  final radians = clamped * math.pi / 180;
  final mercatorY = math.log(
    math.tan(radians) + math.sqrt(math.tan(radians) * math.tan(radians) + 1),
  );
  return ((1 - mercatorY / math.pi) / 2 * (1 << zoom)).floor();
}

double _tileYToLatitude(double y, int zoom) {
  final n = math.pi * (1 - 2 * y / (1 << zoom));
  final exp = math.exp(n);
  final sinh = (exp - 1 / exp) / 2;
  return math.atan(sinh) * 180 / math.pi;
}

Uint8List _maybeGunzip(Uint8List data) {
  if (data.length < 2 || data[0] != 0x1f || data[1] != 0x8b) return data;
  return Uint8List.fromList(GZipCodec().decode(data));
}

List<_SearchFeature> _decodeTile(Uint8List bytes) {
  final reader = _ProtoReader(bytes);
  final features = <_SearchFeature>[];
  while (!reader.done) {
    final tag = reader.varint();
    if (tag >> 3 == 3 && tag & 7 == 2) {
      features.addAll(_decodeLayer(reader.bytes()));
    } else {
      reader.skip(tag & 7);
    }
  }
  return features;
}

List<_SearchFeature> _decodeLayer(Uint8List bytes) {
  final reader = _ProtoReader(bytes);
  var name = '';
  var extent = 4096;
  final keys = <String>[];
  final values = <Object?>[];
  final features = <Uint8List>[];
  while (!reader.done) {
    final tag = reader.varint();
    switch (tag) {
      case 10:
        name = reader.string();
      case 18:
        features.add(reader.bytes());
      case 26:
        keys.add(reader.string());
      case 34:
        values.add(_decodeValue(reader.bytes()));
      case 40:
        extent = reader.varint();
      default:
        reader.skip(tag & 7);
    }
  }
  final decodedFeatures = <_SearchFeature>[];
  for (final feature in features) {
    final decoded = _decodeFeature(feature, name, extent, keys, values);
    if (decoded != null) decodedFeatures.add(decoded);
  }
  return decodedFeatures;
}

Object? _decodeValue(Uint8List bytes) {
  final reader = _ProtoReader(bytes);
  Object? value;
  while (!reader.done) {
    final tag = reader.varint();
    switch (tag) {
      case 10:
        value = reader.string();
      case 21:
        value = reader.fixed32Float();
      case 25:
        value = reader.fixed64Double();
      case 32:
        value = reader.varint();
      case 40:
        value = reader.varint();
      case 48:
        final encoded = reader.varint();
        value = (encoded >> 1) ^ -(encoded & 1);
      case 56:
        value = reader.varint() != 0;
      default:
        reader.skip(tag & 7);
    }
  }
  return value;
}

_SearchFeature? _decodeFeature(
  Uint8List bytes,
  String layer,
  int extent,
  List<String> keys,
  List<Object?> values,
) {
  final reader = _ProtoReader(bytes);
  var tags = <int>[];
  var geometry = <int>[];
  while (!reader.done) {
    final tag = reader.varint();
    switch (tag) {
      case 18:
        tags = reader.packedVarints();
      case 34:
        geometry = reader.packedVarints();
      default:
        reader.skip(tag & 7);
    }
  }

  final properties = <String, Object?>{};
  for (var i = 0; i + 1 < tags.length; i += 2) {
    final keyIndex = tags[i];
    final valueIndex = tags[i + 1];
    if (keyIndex < keys.length && valueIndex < values.length) {
      properties[keys[keyIndex]] = values[valueIndex];
    }
  }
  if (!properties.keys.any(
    (key) =>
        key == 'name' ||
        key.startsWith('name:') ||
        key == 'housenumber' ||
        key == 'house_number' ||
        key == 'addr:housenumber',
  )) {
    return null;
  }

  var x = 0;
  var y = 0;
  var index = 0;
  var pointCount = 0;
  var sumX = 0.0;
  var sumY = 0.0;
  while (index < geometry.length) {
    final command = geometry[index++];
    final commandId = command & 7;
    final count = command >> 3;
    if (commandId != 1 && commandId != 2) continue;
    for (var i = 0; i < count && index + 1 < geometry.length; i++) {
      final dx = geometry[index++];
      final dy = geometry[index++];
      x += (dx >> 1) ^ -(dx & 1);
      y += (dy >> 1) ^ -(dy & 1);
      sumX += x;
      sumY += y;
      pointCount++;
    }
  }
  if (pointCount == 0) return null;
  return _SearchFeature(
    layer: layer,
    extent: extent,
    properties: properties,
    x: sumX / pointCount,
    y: sumY / pointCount,
  );
}

class _SearchFeature {
  const _SearchFeature({
    required this.layer,
    required this.extent,
    required this.properties,
    required this.x,
    required this.y,
  });

  final String layer;
  final int extent;
  final Map<String, Object?> properties;
  final double x;
  final double y;
}

class _ProtoReader {
  _ProtoReader(this.data);

  final Uint8List data;
  int offset = 0;
  bool get done => offset >= data.length;

  int varint() {
    var result = 0;
    var shift = 0;
    while (offset < data.length && shift < 64) {
      final byte = data[offset++];
      result |= (byte & 0x7f) << shift;
      if (byte < 0x80) return result;
      shift += 7;
    }
    throw const FormatException('Invalid vector tile varint.');
  }

  Uint8List bytes() {
    final length = varint();
    if (length < 0 || offset + length > data.length) {
      throw const FormatException('Invalid vector tile field length.');
    }
    final result = Uint8List.sublistView(data, offset, offset + length);
    offset += length;
    return result;
  }

  String string() => utf8.decode(bytes(), allowMalformed: true);

  List<int> packedVarints() {
    final packed = _ProtoReader(bytes());
    final result = <int>[];
    while (!packed.done) {
      result.add(packed.varint());
    }
    return result;
  }

  double fixed32Float() {
    if (offset + 4 > data.length) {
      throw const FormatException('Invalid vector tile float.');
    }
    final value = ByteData.sublistView(
      data,
      offset,
      offset + 4,
    ).getFloat32(0, Endian.little);
    offset += 4;
    return value;
  }

  double fixed64Double() {
    if (offset + 8 > data.length) {
      throw const FormatException('Invalid vector tile double.');
    }
    final value = ByteData.sublistView(
      data,
      offset,
      offset + 8,
    ).getFloat64(0, Endian.little);
    offset += 8;
    return value;
  }

  void skip(int wireType) {
    switch (wireType) {
      case 0:
        varint();
      case 1:
        offset += 8;
      case 2:
        offset += varint();
      case 5:
        offset += 4;
      default:
        throw FormatException('Unsupported vector tile wire type: $wireType');
    }
    if (offset > data.length) {
      throw const FormatException('Invalid vector tile field.');
    }
  }
}
