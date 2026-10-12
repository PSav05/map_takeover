import 'dart:convert';

import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart'
    as vector;

class MbTilesLayerFilterOption {
  const MbTilesLayerFilterOption({required this.id, required this.label});

  final String id;
  final String label;
}

class MbTilesFeatureFilterOption {
  const MbTilesFeatureFilterOption({
    required this.id,
    required this.layerId,
    required this.label,
    required this.description,
    required this.property,
    required this.value,
  });

  final String id;
  final String layerId;
  final String label;
  final String description;
  final String property;
  final Object value;
}

const _knownLayerLabels = <String, String>{
  'aerodrome_label': 'Airports',
  'aeroway': 'Airport features',
  'boundary': 'Administrative boundaries',
  'building': 'Buildings',
  'housenumber': 'House numbers',
  'landcover': 'Land cover',
  'landuse': 'Land use',
  'mountain_peak': 'Mountain peaks',
  'park': 'Parks',
  'place': 'Places',
  'poi': 'Points of interest',
  'transportation': 'Roads and railways',
  'transportation_name': 'Road and route names',
  'water': 'Water areas',
  'water_name': 'Water names',
  'waterway': 'Waterways',
};

const _layerDescriptions = <String, String>{
  'aerodrome_label': 'Airport and airfield names.',
  'aeroway': 'Runways, taxiways, terminals, and other airport structures.',
  'boundary': 'Country, regional, and local administrative borders.',
  'building': 'Building footprints and their outlines.',
  'housenumber': 'Individual street address numbers.',
  'landcover': 'Natural surfaces such as forest, grass, and wetlands.',
  'landuse': 'Developed, residential, and industrial areas.',
  'mountain_peak': 'Named mountain peaks and elevation points.',
  'park': 'Parks, protected areas, and nature reserves.',
  'place': 'Settlements from cities down to villages.',
  'poi': 'Shops, services, attractions, and public facilities.',
  'transportation': 'Roads, paths, railways, and other routes.',
  'transportation_name': 'Street, road, and route labels.',
  'water': 'Lakes, ponds, seas, and other water areas.',
  'water_name': 'Names shown on lakes, seas, and other water.',
  'waterway': 'Rivers, canals, and other flowing water.',
};

const _boundaryDescriptions = <int, String>{
  2: 'International country borders.',
  3: 'Large regional divisions within countries.',
  4: 'Major regional borders, such as Finland’s regions.',
  5: 'Smaller regional and county-level borders.',
  6: 'Municipality-level borders, including Finnish municipalities.',
  7: 'Local administrative divisions within municipalities.',
  8: 'Sub-municipal areas and local districts.',
  9: 'Smaller local administrative areas.',
  10: 'The smallest mapped administrative divisions.',
};

const _categoryDescriptions = <String, String>{
  'aerialway': 'Cable-car and other overhead transport routes.',
  'apron': 'Paved aircraft parking and service areas.',
  'bank': 'Banks and cash services.',
  'bar': 'Bars and pubs.',
  'cafe': 'Cafes and coffee shops.',
  'cycleway': 'Routes designated for cycling.',
  'ferry': 'Ferry routes and terminals.',
  'footway': 'Pedestrian paths and walkways.',
  'fuel': 'Vehicle fuel stations.',
  'hospital': 'Hospitals and major medical facilities.',
  'lake': 'Lakes and inland water bodies.',
  'minor': 'Local streets and residential roads.',
  'motorway': 'Motorways and their connecting ramps.',
  'path': 'General paths and trails.',
  'primary': 'Major roads connecting important towns and areas.',
  'rail': 'Railway lines and rail transport features.',
  'river': 'Rivers and major flowing water.',
  'secondary': 'Important roads between towns and districts.',
  'tertiary': 'Connecting roads within towns and rural areas.',
  'track': 'Unpaved and agricultural tracks.',
  'trunk': 'Major routes below motorway standard.',
  'village': 'Small settlements and villages.',
  'wood': 'Woodland and forest cover.',
};

const _featureCategories = <String, Map<String, List<Object>>>{
  'aeroway': {
    'class': ['apron', 'gate', 'helipad', 'runway', 'taxiway', 'terminal'],
  },
  'boundary': {
    'admin_level': [2, 3, 4, 5, 6, 7, 8, 9, 10],
  },
  'landcover': {
    'class': ['farmland', 'grass', 'rock', 'sand', 'wetland', 'wood'],
    'subclass': [
      'allotments',
      'bare_rock',
      'beach',
      'bog',
      'farmland',
      'fell',
      'forest',
      'golf_course',
      'grass',
      'grassland',
      'heath',
      'meadow',
      'orchard',
      'park',
      'plant_nursery',
      'recreation_ground',
      'sand',
      'scree',
      'scrub',
      'wetland',
      'wood',
    ],
  },
  'landuse': {
    'class': [
      'cemetery',
      'college',
      'commercial',
      'hospital',
      'industrial',
      'kindergarten',
      'military',
      'parking',
      'pitch',
      'quarry',
      'railway',
      'residential',
      'retail',
      'school',
      'stadium',
      'theme_park',
      'track',
      'zoo',
    ],
  },
  'mountain_peak': {
    'class': ['volcano'],
  },
  'park': {
    'class': [
      'national_park',
      'nature_reserve',
      'protected_area',
      'regional_park',
    ],
  },
  'place': {
    'class': [
      'city',
      'continent',
      'country',
      'hamlet',
      'island',
      'neighbourhood',
      'suburb',
      'town',
      'village',
    ],
  },
  'poi': {
    'class': [
      'aerodrome',
      'alcohol',
      'bank',
      'bar',
      'cafe',
      'clinic',
      'college',
      'dentist',
      'doctors',
      'fast_food',
      'fuel',
      'hospital',
      'library',
      'museum',
      'park',
      'pharmacy',
      'police',
      'post',
      'restaurant',
      'school',
      'supermarket',
      'toilets',
      'town_hall',
      'university',
    ],
    'subclass': [
      'attraction',
      'castle',
      'ferry_terminal',
      'halt',
      'memorial',
      'monument',
      'museum',
      'station',
      'viewpoint',
    ],
  },
  'transportation': {
    'class': [
      'aerialway',
      'ferry',
      'minor',
      'motorway',
      'path',
      'primary',
      'raceway',
      'rail',
      'secondary',
      'tertiary',
      'track',
      'trunk',
    ],
    'subclass': ['cycleway', 'drag_lift', 'footway', 'path', 'rail', 't-bar'],
  },
  'transportation_name': {
    'class': [
      'ferry',
      'minor',
      'motorway',
      'path',
      'primary',
      'rail',
      'secondary',
      'tertiary',
      'trunk',
    ],
  },
  'water': {
    'class': ['lake', 'ocean', 'pond', 'river', 'swimming_pool'],
  },
  'waterway': {
    'class': ['canal', 'river'],
  },
};

List<MbTilesLayerFilterOption> parseMbTilesLayerFilterOptions(
  String? metadataJson,
) {
  if (metadataJson == null || metadataJson.trim().isEmpty) {
    return const [];
  }

  final decoded = jsonDecode(metadataJson);
  if (decoded is! Map<String, dynamic> || decoded['vector_layers'] is! List) {
    return const [];
  }

  final options = <MbTilesLayerFilterOption>[];
  final seenIds = <String>{};
  for (final layer in decoded['vector_layers'] as List) {
    if (layer is! Map<String, dynamic>) continue;
    final id = layer['id'];
    if (id is! String || id.trim().isEmpty || !seenIds.add(id)) continue;
    options.add(
      MbTilesLayerFilterOption(
        id: id,
        label: _knownLayerLabels[id] ?? _humanizeLayerId(id),
      ),
    );
  }
  return List.unmodifiable(options);
}

List<MbTilesFeatureFilterOption> parseMbTilesFeatureFilterOptions(
  String? metadataJson,
) {
  if (metadataJson == null || metadataJson.trim().isEmpty) {
    return const [];
  }
  final decoded = jsonDecode(metadataJson);
  if (decoded is! Map<String, dynamic> || decoded['vector_layers'] is! List) {
    return const [];
  }

  final options = <MbTilesFeatureFilterOption>[];
  for (final layer in decoded['vector_layers'] as List) {
    if (layer is! Map<String, dynamic>) continue;
    final layerId = layer['id'];
    final fields = layer['fields'];
    if (layerId is! String || fields is! Map<String, dynamic>) continue;
    final categories = _featureCategories[layerId];
    if (categories == null) continue;
    for (final entry in categories.entries) {
      if (!fields.containsKey(entry.key)) continue;
      for (final value in entry.value) {
        options.add(
          MbTilesFeatureFilterOption(
            id: '$layerId:${entry.key}:$value',
            layerId: layerId,
            label: _categoryLabel(layerId, entry.key, value),
            description: _categoryDescription(layerId, entry.key, value),
            property: entry.key,
            value: value,
          ),
        );
      }
      options.add(
        MbTilesFeatureFilterOption(
          id: '$layerId:${entry.key}:other',
          layerId: layerId,
          label: 'Other ${_titleCase(entry.key)}',
          description: 'Show values not listed in the categories above.',
          property: '__other__:${entry.key}',
          value: '__other__',
        ),
      );
    }
  }
  return List.unmodifiable(options);
}

String mbTilesLayerDescription(String layerId) =>
    _layerDescriptions[layerId] ?? 'Features from the $layerId map layer.';

String mbTilesFeaturePropertyLabel(String property) => switch (property) {
  'class' => 'Feature type',
  'subclass' => 'Specific type',
  'admin_level' => 'Boundary level',
  _ => _titleCase(property),
};

String _categoryLabel(String layerId, String property, Object value) {
  if (property == 'admin_level' && value is int) {
    return 'Level $value · ${_boundaryLevelName(value)}';
  }
  return _titleCase(value.toString().replaceAll('_', ' '));
}

String _categoryDescription(String layerId, String property, Object value) {
  if (property == 'admin_level' && value is int) {
    return _boundaryDescriptions[value] ??
        'Administrative boundary level $value.';
  }
  if (value is String && _categoryDescriptions.containsKey(value)) {
    return _categoryDescriptions[value]!;
  }
  final category = _titleCase(value.toString().replaceAll('_', ' '));
  final layer = _knownLayerLabels[layerId] ?? _humanizeLayerId(layerId);
  return 'Show $category features in $layer.';
}

String _boundaryLevelName(int level) => switch (level) {
  2 => 'Country',
  3 => 'Large region',
  4 => 'Region',
  5 => 'County',
  6 => 'Municipality',
  7 => 'Local division',
  8 => 'District',
  9 => 'Local area',
  10 => 'Small area',
  _ => 'Administrative area',
};

vector.Theme buildFilteredMbTilesTheme({
  required Map<String, Object?> styleDocument,
  required Set<String> visibleLayerIds,
  required Set<String> enabledFeatureFilterIds,
  required List<MbTilesFeatureFilterOption> featureFilterOptions,
  required String styleId,
}) {
  final layersJson = styleDocument['layers'];
  final filteredLayers = <Map<String, Object?>>[];
  if (layersJson is List) {
    for (final rawLayer in layersJson) {
      if (rawLayer is! Map) continue;
      final layer = Map<String, Object?>.from(rawLayer);
      final sourceLayer = layer['source-layer'];
      if (sourceLayer is! String) {
        filteredLayers.add(layer);
        continue;
      }
      if (!visibleLayerIds.contains(sourceLayer)) continue;

      final categoriesByProperty = <String, List<MbTilesFeatureFilterOption>>{};
      for (final option in featureFilterOptions) {
        if (option.layerId != sourceLayer) continue;
        final property = option.property.startsWith('__other__:')
            ? option.property.substring(10)
            : option.property;
        (categoriesByProperty[property] ??= []).add(option);
      }
      final propertyFilters = <Object?>[];
      for (final entry in categoriesByProperty.entries) {
        final selectedOptions = entry.value
            .where((option) => enabledFeatureFilterIds.contains(option.id))
            .toList();
        if (selectedOptions.length == entry.value.length) continue;

        final knownExpressions = <Object?>[];
        final selectedExpressions = <Object?>[];
        var otherSelected = false;
        for (final option in entry.value) {
          if (option.property.startsWith('__other__:')) {
            otherSelected = enabledFeatureFilterIds.contains(option.id);
            continue;
          }
          final expression = [
            '==',
            ['get', option.property],
            option.value,
          ];
          knownExpressions.add(expression);
          if (enabledFeatureFilterIds.contains(option.id)) {
            selectedExpressions.add(expression);
          }
        }
        if (otherSelected) {
          selectedExpressions.add([
            '!',
            ['any', ...knownExpressions],
          ]);
        }
        propertyFilters.add(
          selectedExpressions.isEmpty
              ? ['==', 1, 0]
              : selectedExpressions.length == 1
              ? selectedExpressions.single
              : ['any', ...selectedExpressions],
        );
      }
      if (categoriesByProperty.isNotEmpty) {
        final originalFilter = layer['filter'];
        layer['filter'] = ['all', ?originalFilter, ...propertyFilters];
      }
      filteredLayers.add(layer);
    }
  }

  final visibleLayerKey = visibleLayerIds.toList()..sort();
  final enabledFeatureKey = enabledFeatureFilterIds.toList()..sort();
  return const vector.ThemeReader().read(
    {...styleDocument, 'layers': filteredLayers},
    id: '$styleId-${visibleLayerKey.join('-')}-${enabledFeatureKey.join('-')}',
  );
}

String _titleCase(String value) => value
    .split(' ')
    .where((part) => part.isNotEmpty)
    .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
    .join(' ');

String _humanizeLayerId(String id) => id
    .split('_')
    .where((part) => part.isNotEmpty)
    .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
    .join(' ');
