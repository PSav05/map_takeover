import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:map_takeover/offline_map_search.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('searches names and detailed addresses in offline tiles', () async {
    final directory = await Directory.systemTemp.createTemp('offline-search-');
    final archivePath = '${directory.path}\\fixture.mbtiles';
    final database = sqlite3.open(archivePath);
    database.execute(
      'CREATE TABLE tiles ('
      'zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)',
    );

    final helsinkiTile = _tileCoordinate(60.17, 24.94, 8);
    database.execute('INSERT INTO tiles VALUES (?, ?, ?, ?)', [
      8,
      helsinkiTile.$1,
      (1 << 8) - 1 - helsinkiTile.$2,
      _makeTile({'name': 'Helsinki'}),
    ]);

    final addressTile = _tileCoordinate(60.17, 24.94, 14);
    database.execute('INSERT INTO tiles VALUES (?, ?, ?, ?)', [
      14,
      addressTile.$1,
      (1 << 14) - 1 - addressTile.$2,
      _makeTile({'housenumber': '12', 'street': 'Main Street'}),
    ]);
    database.execute('INSERT INTO tiles VALUES (?, ?, ?, ?)', [
      14,
      addressTile.$1,
      (1 << 14) - 1 - addressTile.$2,
      _makeAddressTile(),
    ]);
    database.close();

    try {
      final broadResults = await searchOfflineMap(
        archivePath: archivePath,
        query: 'helsinki',
        maximumZoom: 14,
        visibleBounds: LatLngBounds(const LatLng(55, 15), const LatLng(65, 35)),
      );
      expect(broadResults.map((result) => result.name), contains('Helsinki'));

      final addressResults = await searchOfflineMap(
        archivePath: archivePath,
        query: '12 Main Street',
        maximumZoom: 14,
        visibleBounds: LatLngBounds(const LatLng(55, 15), const LatLng(65, 35)),
      );
      expect(addressResults, hasLength(1));
      expect(addressResults.single.name, 'Main Street 12');
      expect(addressResults.single.detail, 'House number · Main Street 12');

      final separatedAddressResults = await searchOfflineMap(
        archivePath: archivePath,
        query: 'Verkkotie 3',
        maximumZoom: 14,
        visibleBounds: LatLngBounds(const LatLng(55, 15), const LatLng(65, 35)),
      );
      expect(separatedAddressResults, hasLength(1));
      expect(separatedAddressResults.single.name, 'Verkkotie 3');
      expect(separatedAddressResults.single.detail, 'Address');
    } finally {
      await directory.delete(recursive: true);
    }
  });
}

(int, int) _tileCoordinate(double latitude, double longitude, int zoom) {
  final count = 1 << zoom;
  final x = ((longitude + 180) / 360 * count).floor();
  final radians = latitude * math.pi / 180;
  final y =
      ((1 - math.log(math.tan(radians) + 1 / math.cos(radians)) / math.pi) /
              2 *
              count)
          .floor();
  return (x, y);
}

Uint8List _makeTile(
  Map<String, String> properties, {
  String layerName = 'housenumber',
}) => Uint8List.fromList(_fieldBytes(3, _makeLayer(layerName, properties)));

Uint8List _makeAddressTile() => Uint8List.fromList([
  ..._fieldBytes(3, _makeLayer('housenumber', {'housenumber': '3'})),
  ..._fieldBytes(3, _makeLayer('transportation_name', {'name': 'Verkkotie'})),
]);

List<int> _makeLayer(String layerName, Map<String, String> properties) {
  final keys = properties.keys.toList();
  final values = properties.values.toList();
  final tags = <int>[];
  for (var i = 0; i < keys.length; i++) {
    tags.addAll([i, i]);
  }
  final feature = <int>[
    ..._fieldBytes(2, _packed(tags)),
    ..._fieldVarint(3, 1),
    ..._fieldBytes(4, _packed([9, 4096, 4096])),
  ];
  final layer = <int>[
    ..._fieldBytes(1, layerName.codeUnits),
    ..._fieldBytes(2, feature),
    for (final key in keys) ..._fieldBytes(3, key.codeUnits),
    for (final value in values)
      ..._fieldBytes(4, _fieldBytes(1, value.codeUnits)),
    ..._fieldVarint(5, 4096),
  ];
  return layer;
}

List<int> _packed(List<int> values) {
  final content = <int>[];
  for (final value in values) {
    content.addAll(_varint(value));
  }
  return content;
}

List<int> _fieldBytes(int field, List<int> bytes) => [
  ..._varint((field << 3) | 2),
  ..._varint(bytes.length),
  ...bytes,
];

List<int> _fieldVarint(int field, int value) => [
  ..._varint(field << 3),
  ..._varint(value),
];

List<int> _varint(int value) {
  final bytes = <int>[];
  while (value >= 0x80) {
    bytes.add((value & 0x7f) | 0x80);
    value >>= 7;
  }
  bytes.add(value);
  return bytes;
}
