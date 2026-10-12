import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:map_takeover/mbtiles_filters.dart';

void main() {
  test('parses and labels vector layer entries from MBTiles metadata', () {
    final options = parseMbTilesLayerFilterOptions('''
      {
        "vector_layers": [
          {"id": "aerodrome_label"},
          {"id": "aeroway"},
          {"id": "boundary"},
          {"id": "building"},
          {"id": "housenumber"},
          {"id": "landcover"},
          {"id": "landuse"},
          {"id": "mountain_peak"},
          {"id": "park"},
          {"id": "place"},
          {"id": "poi"},
          {"id": "transportation"},
          {"id": "transportation_name"},
          {"id": "water"},
          {"id": "water_name"},
          {"id": "waterway"},
          {"id": "custom_layer"},
          {"id": "poi"}
        ]
      }
    ''');

    expect(options.map((option) => option.id), [
      'aerodrome_label',
      'aeroway',
      'boundary',
      'building',
      'housenumber',
      'landcover',
      'landuse',
      'mountain_peak',
      'park',
      'place',
      'poi',
      'transportation',
      'transportation_name',
      'water',
      'water_name',
      'waterway',
      'custom_layer',
    ]);
    expect(options.first.label, 'Airports');
    expect(options[12].label, 'Road and route names');
    expect(options.last.label, 'Custom Layer');
  });

  test('returns no vector layer options when metadata omits them', () {
    expect(parseMbTilesLayerFilterOptions(null), isEmpty);
    expect(parseMbTilesLayerFilterOptions('{"name":"Raster map"}'), isEmpty);
  });

  test('creates independent filters for road classes', () {
    final theme = const ThemeReader().read({
      'version': 8,
      'layers': [
        {
          'id': 'background',
          'type': 'background',
          'paint': {'background-color': '#ffffff'},
        },
        {
          'id': 'roads',
          'type': 'line',
          'source': 'openmaptiles',
          'source-layer': 'transportation',
          'paint': {'line-color': '#000000'},
        },
        {
          'id': 'poi',
          'type': 'symbol',
          'source': 'openmaptiles',
          'source-layer': 'poi',
          'layout': {'text-field': '{name}'},
        },
      ],
    });
    final styleDocument = {
      'version': 8,
      'layers': [
        {
          'id': 'background',
          'type': 'background',
          'paint': {'background-color': '#ffffff'},
        },
        {
          'id': 'roads',
          'type': 'line',
          'source': 'openmaptiles',
          'source-layer': 'transportation',
          'paint': {'line-color': '#000000'},
        },
      ],
    };
    const categoryOptions = [
      MbTilesFeatureFilterOption(
        id: 'transportation:class:primary',
        layerId: 'transportation',
        label: 'Primary roads',
        description: 'Major roads connecting important towns and areas.',
        property: 'class',
        value: 'primary',
      ),
      MbTilesFeatureFilterOption(
        id: 'transportation:class:motorway',
        layerId: 'transportation',
        label: 'Motorways',
        description: 'Motorways and their connecting ramps.',
        property: 'class',
        value: 'motorway',
      ),
      MbTilesFeatureFilterOption(
        id: 'transportation:class:other',
        layerId: 'transportation',
        label: 'Other road types',
        description: 'Show values not listed in the categories above.',
        property: '__other__:class',
        value: '__other__',
      ),
    ];
    final filtered = buildFilteredMbTilesTheme(
      styleDocument: styleDocument,
      visibleLayerIds: {'transportation'},
      enabledFeatureFilterIds: {'transportation:class:primary'},
      featureFilterOptions: categoryOptions,
      styleId: theme.id,
    );

    final roadLayer = filtered.layers.last;
    expect(
      roadLayer.matches(
        const EvalContext(zoom: 10, properties: {'class': 'primary'}),
      ),
      isTrue,
    );
    expect(
      roadLayer.matches(
        const EvalContext(zoom: 10, properties: {'class': 'motorway'}),
      ),
      isFalse,
    );
  });

  test('combines class and subclass filters independently', () {
    final filtered = buildFilteredMbTilesTheme(
      styleDocument: {
        'version': 8,
        'layers': [
          {
            'id': 'roads',
            'type': 'line',
            'source': 'openmaptiles',
            'source-layer': 'transportation',
            'paint': {'line-color': '#000000'},
          },
        ],
      },
      visibleLayerIds: {'transportation'},
      enabledFeatureFilterIds: {
        'transportation:class:primary',
        'transportation:subclass:cycleway',
      },
      featureFilterOptions: const [
        MbTilesFeatureFilterOption(
          id: 'transportation:class:primary',
          layerId: 'transportation',
          label: 'Primary roads',
          description: 'Major roads connecting important towns and areas.',
          property: 'class',
          value: 'primary',
        ),
        MbTilesFeatureFilterOption(
          id: 'transportation:class:other',
          layerId: 'transportation',
          label: 'Other classes',
          description: 'Show values not listed in the categories above.',
          property: '__other__:class',
          value: '__other__',
        ),
        MbTilesFeatureFilterOption(
          id: 'transportation:subclass:cycleway',
          layerId: 'transportation',
          label: 'Cycleways',
          description: 'Routes designated for cycling.',
          property: 'subclass',
          value: 'cycleway',
        ),
        MbTilesFeatureFilterOption(
          id: 'transportation:subclass:other',
          layerId: 'transportation',
          label: 'Other subclasses',
          description: 'Show values not listed in the categories above.',
          property: '__other__:subclass',
          value: '__other__',
        ),
      ],
      styleId: 'categories',
    );
    final roadLayer = filtered.layers.single;

    expect(
      roadLayer.matches(
        const EvalContext(
          zoom: 10,
          properties: {'class': 'primary', 'subclass': 'cycleway'},
        ),
      ),
      isTrue,
    );
    expect(
      roadLayer.matches(
        const EvalContext(
          zoom: 10,
          properties: {'class': 'motorway', 'subclass': 'rail'},
        ),
      ),
      isFalse,
    );
    expect(
      roadLayer.matches(
        const EvalContext(
          zoom: 10,
          properties: {'class': 'minor', 'subclass': 'cycleway'},
        ),
      ),
      isFalse,
    );
  });

  test('reads granular categories from fields declared by the archive', () {
    const metadata = '''
      {
        "vector_layers": [
          {
            "id": "transportation",
            "fields": {"class": "String", "subclass": "String"}
          },
          {
            "id": "building",
            "fields": {"render_height": "Number"}
          }
        ]
      }
    ''';

    final options = parseMbTilesFeatureFilterOptions(metadata);
    expect(
      options.map((option) => option.id),
      containsAll([
        'transportation:class:motorway',
        'transportation:class:primary',
        'transportation:subclass:cycleway',
        'transportation:class:other',
      ]),
    );
    expect(options.where((option) => option.layerId == 'building'), isEmpty);
  });

  test('describes administrative boundary levels in plain language', () {
    const metadata = '''
      {
        "vector_layers": [
          {
            "id": "boundary",
            "fields": {"admin_level": "Number"}
          }
        ]
      }
    ''';

    final options = parseMbTilesFeatureFilterOptions(metadata);
    final countryLevel = options.singleWhere(
      (option) => option.id == 'boundary:admin_level:2',
    );
    final municipalityLevel = options.singleWhere(
      (option) => option.id == 'boundary:admin_level:6',
    );

    expect(countryLevel.label, 'Level 2 · Country');
    expect(countryLevel.description, 'International country borders.');
    expect(municipalityLevel.label, 'Level 6 · Municipality');
    expect(
      municipalityLevel.description,
      'Municipality-level borders, including Finnish municipalities.',
    );
  });
}
