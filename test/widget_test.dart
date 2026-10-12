import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:geo_route_finder/geo_route_finder.dart';
import 'package:map_takeover/main.dart';
import 'package:map_takeover/offline_routing.dart';
import 'package:map_takeover/routing_bundle.dart';
import 'package:mgrs_dart/mgrs_dart.dart';
import 'package:path/path.dart' as p;

void main() {
  testWidgets('prompts for an offline map archive', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());

    expect(find.text('Offline Maps'), findsOneWidget);
    expect(find.text('FINLAND · OFFLINE'), findsNothing);
    expect(find.text('Your map, offline'), findsOneWidget);
    expect(find.text('Choose map file'), findsOneWidget);
    expect(find.textContaining('.mbtiles or vector .gpkg'), findsOneWidget);
    expect(find.textContaining('open automatically'), findsOneWidget);
    expect(find.byType(SafeArea), findsWidgets);
  });

  testWidgets('drawer toggles dark mode', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());

    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));

    final themeToggle = find.byKey(const Key('dark_mode_toggle'));
    await tester.ensureVisible(themeToggle);
    expect(tester.widget<SwitchListTile>(themeToggle).value, isFalse);
    await tester.tap(themeToggle);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<SwitchListTile>(themeToggle).value, isTrue);
  });

  testWidgets('drawer exposes opt-in location and direction controls', (
    tester,
  ) async {
    await tester.pumpWidget(const FinlandMapApp());
    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));

    final enhancedLocation = find.byKey(const Key('enhanced_location_toggle'));
    await tester.ensureVisible(enhancedLocation);
    expect(tester.widget<SwitchListTile>(enhancedLocation).value, isFalse);
    await tester.tap(enhancedLocation);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(enhancedLocation).value, isTrue);

    final drawerScroll = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('direction_line_toggle')),
      120,
      scrollable: drawerScroll.first,
    );
    expect(find.byKey(const Key('direction_line_toggle')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('direction_line_length_slider')),
      120,
      scrollable: drawerScroll.first,
    );
    expect(
      find.byKey(const Key('direction_line_length_slider')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('direction_line_width_slider')),
      120,
      scrollable: drawerScroll.first,
    );
    expect(
      find.byKey(const Key('direction_line_width_slider')),
      findsOneWidget,
    );
  });

  test('converts coordinates to MGRS for marker copy actions', () {
    expect(
      Mgrs.forward([-115.08209766323476, 36.236123461597515], 5),
      '11SPA7234911844',
    );
  });

  test('builds a right-turn instruction from offline route geometry', () {
    final geometry = [
      const GeoCoordinate(lat: 60, lon: 24),
      const GeoCoordinate(lat: 60.001, lon: 24),
      const GeoCoordinate(lat: 60.001, lon: 24.002),
    ];

    final instructions = buildRouteInstructions(geometry);

    expect(instructions, hasLength(1));
    expect(instructions.single.text, 'Turn right');
    expect(instructions.single.distanceAlongRoute, greaterThan(100));
  });

  test('does not invent a turn for straight route geometry', () {
    final geometry = [
      const GeoCoordinate(lat: 60, lon: 24),
      const GeoCoordinate(lat: 60.001, lon: 24),
      const GeoCoordinate(lat: 60.002, lon: 24),
    ];

    expect(buildRouteInstructions(geometry), isEmpty);
  });

  test('estimates route progress from the closest route point', () {
    final geometry = [
      const GeoCoordinate(lat: 60, lon: 24),
      const GeoCoordinate(lat: 60.001, lon: 24),
      const GeoCoordinate(lat: 60.001, lon: 24.002),
    ];

    final progress = routeProgressMeters(
      geometry,
      const GeoCoordinate(lat: 60.001, lon: 24.001),
    );

    expect(progress, greaterThan(150));
    expect(progress, lessThan(250));
  });

  test('routing bundles identify and include both travel mode graphs', () {
    final manifest = RoutingBundleManifest.parse(
      RoutingBundleManifest(regionName: 'Finland').toJson(),
    );

    expect(manifest.regionName, 'Finland');
    expect(routingBundleProfiles, containsAll(['car', 'bicycle']));
    expect(routingBundleGraphFileName('car', 'graph'), contains('_car.graph'));
    expect(
      routingBundleGraphFileName('bicycle', 'meta'),
      contains('_bicycle.meta'),
    );
    expect(
      () => RoutingBundleManifest.parse({
        ...RoutingBundleManifest(regionName: 'Finland').toJson(),
        'profiles': ['car'],
      }),
      throwsFormatException,
    );
  });

  test('imports prebuilt graph bundles in a background isolate', () async {
    final temporaryDirectory = await Directory.systemTemp.createTemp(
      'routing-bundle-test-',
    );
    try {
      final archive = Archive()
        ..addFile(
          ArchiveFile.string(
            routingBundleManifestName,
            jsonEncode(RoutingBundleManifest(regionName: 'Finland').toJson()),
          ),
        );
      for (final profile in routingBundleProfiles) {
        archive
          ..addFile(
            ArchiveFile.bytes(routingBundleGraphFileName(profile, 'graph'), [
              1,
              2,
              3,
            ]),
          )
          ..addFile(
            ArchiveFile.bytes(routingBundleGraphFileName(profile, 'index'), [
              4,
              5,
              6,
            ]),
          )
          ..addFile(
            ArchiveFile.string(
              routingBundleGraphFileName(profile, 'meta'),
              jsonEncode({
                'formatVersion': kGraphFormatVersion,
                'profileName': profile,
                'nodeCount': 2,
                'edgeCount': 2,
              }),
            ),
          );
      }

      final archivePath = p.join(temporaryDirectory.path, 'routing.zip');
      await File(archivePath).writeAsBytes(
        ZipEncoder().encodeBytes(archive, level: ZipFileEncoder.store),
      );
      final destinationPath = p.join(temporaryDirectory.path, 'installed');
      final regionName = await compute(
        extractRoutingBundle,
        RoutingBundleImportRequest(
          archivePath: archivePath,
          stagingDirectoryPath: destinationPath,
        ),
      );

      expect(regionName, 'Finland');
      for (final profile in routingBundleProfiles) {
        expect(
          await File(
            p.join(
              destinationPath,
              routingBundleGraphFileName(profile, 'graph'),
            ),
          ).exists(),
          isTrue,
        );
      }
    } finally {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  testWidgets('drawer has a separate map overlays section', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());

    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));

    final drawerScroll = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('MAP OVERLAYS'),
      200,
      scrollable: drawerScroll.first,
    );
    expect(find.text('MAP OVERLAYS'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Open a map to choose overlays'),
      120,
      scrollable: drawerScroll.first,
    );
    expect(find.text('Open a map to choose overlays'), findsOneWidget);
  });

  testWidgets('drawer exposes offline routing data controls', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());
    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));

    final drawerScroll = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('OFFLINE ROUTING'),
      160,
      scrollable: drawerScroll.first,
    );

    expect(find.text('OFFLINE ROUTING'), findsOneWidget);
    expect(find.text('Import prebuilt routing data'), findsOneWidget);
    expect(find.textContaining('routing bundle .zip'), findsOneWidget);
  });

  testWidgets('drawer includes the saved points section', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());
    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));

    final drawerScroll = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('SAVED POINTS'),
      160,
      scrollable: drawerScroll.first,
    );

    expect(find.text('SAVED POINTS'), findsOneWidget);
    expect(find.text('No saved points'), findsOneWidget);
    expect(find.textContaining('Long-press the map'), findsOneWidget);
  });

  testWidgets('drawer filter is available without labels-only controls', (
    tester,
  ) async {
    await tester.pumpWidget(const FinlandMapApp());

    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));

    final drawerScroll = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('FILTER'),
      200,
      scrollable: drawerScroll.first,
    );

    expect(find.text('Open a vector MBTiles map'), findsOneWidget);
    expect(find.text('Labels only'), findsNothing);
    expect(find.byKey(const Key('labels_only_toggle')), findsNothing);
    expect(find.byKey(const Key('drawer_labels_only_toggle')), findsNothing);
  });

  testWidgets('credits are available from a separate screen', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());

    await tester.tap(find.byTooltip('Credits & licenses'));
    await tester.pumpAndSettle();
    expect(find.byType(CreditsPage), findsOneWidget);
    expect(find.text('Built on open data'), findsOneWidget);
    expect(find.text('OpenMapTiles'), findsWidgets);
    expect(find.text('OpenStreetMap'), findsWidgets);
  });

  testWidgets('credits can also be opened from the drawer', (tester) async {
    await tester.pumpWidget(const FinlandMapApp());

    await tester.dragFrom(const Offset(5, 300), const Offset(400, 0));
    await tester.pump(const Duration(milliseconds: 500));
    final drawerScroll = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('Credits & licenses'),
      160,
      scrollable: drawerScroll.first,
    );
    await tester.tap(find.text('Credits & licenses'));
    await tester.pumpAndSettle();

    expect(find.byType(CreditsPage), findsOneWidget);
    expect(find.text('Built on open data'), findsOneWidget);
  });

  testWidgets('map scale ruler reflects the current map scale', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MapScaleIndicator(zoom: 10, latitude: 60, isDark: false),
        ),
      ),
    );

    expect(find.byKey(const Key('map_scale_indicator')), findsOneWidget);
    expect(find.text('5.0 km'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MapScaleIndicator(zoom: 14, latitude: 60, isDark: false),
        ),
      ),
    );
    expect(find.text('500 m'), findsOneWidget);
  });

  test('bundled style renders the expected OpenMapTiles layers', () async {
    final source = await rootBundle.loadString('assets/finland-map-style.json');
    final style = const ThemeReader().read(
      jsonDecode(source) as Map<String, dynamic>,
    );

    expect(
      style.referencedSourceLayers['openmaptiles'],
      containsAll([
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
      ]),
    );
  });

  test('dark map style covers the same vector source layers', () async {
    final source = await rootBundle.loadString(
      'assets/finland-map-dark-style.json',
    );
    final style = const ThemeReader().read(
      jsonDecode(source) as Map<String, dynamic>,
    );

    expect(
      style.referencedSourceLayers['openmaptiles'],
      containsAll([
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
      ]),
    );
  });
}
