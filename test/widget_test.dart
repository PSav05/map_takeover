import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:map_takeover/main.dart';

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
    expect(find.text('Open a map to choose overlays'), findsOneWidget);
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
