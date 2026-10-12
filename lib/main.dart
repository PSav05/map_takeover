import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show compute, defaultTargetPlatform, kIsWeb, setEquals, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart'
    as vector;
import 'package:flutter_map_vector_tiles_mbtiles/flutter_map_vector_tiles_mbtiles.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:map_takeover/geopackage_data.dart';
import 'package:map_takeover/mbtiles_filters.dart';
import 'package:latlong2/latlong.dart';
import 'package:geo_route_finder/geo_route_finder.dart';
import 'package:map_takeover/offline_routing.dart';
import 'package:map_takeover/offline_map_search.dart';
import 'package:map_takeover/routing_bundle.dart';
import 'package:mgrs_dart/mgrs_dart.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

void main() {
  runApp(const FinlandMapApp());
}

class FinlandMapApp extends StatefulWidget {
  const FinlandMapApp({super.key});

  @override
  State<FinlandMapApp> createState() => _FinlandMapAppState();
}

class _FinlandMapAppState extends State<FinlandMapApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  ThemeMode _themeMode = ThemeMode.light;

  @override
  Widget build(BuildContext context) {
    const forest = Color(0xFF215C48);
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Offline Maps',
      theme: _buildTheme(forest, Brightness.light),
      darkTheme: _buildTheme(forest, Brightness.dark),
      themeMode: _themeMode,
      home: FinlandMapPage(
        themeMode: _themeMode,
        onThemeModeChanged: (mode) => setState(() => _themeMode = mode),
        onCreditsSelected: _openCredits,
      ),
    );
  }

  ThemeData _buildTheme(Color seedColor, Brightness brightness) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colorScheme.surface,
      useMaterial3: true,
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        scrolledUnderElevation: 0,
      ),
    );
  }

  void _openCredits() {
    _navigatorKey.currentState?.push<void>(
      MaterialPageRoute<void>(builder: (_) => const CreditsPage()),
    );
  }
}

class FinlandMapPage extends StatefulWidget {
  const FinlandMapPage({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.onCreditsSelected,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final VoidCallback onCreditsSelected;

  @override
  State<FinlandMapPage> createState() => _FinlandMapPageState();
}

class _FinlandMapPageState extends State<FinlandMapPage> {
  static const _sourceId = 'openmaptiles';
  static const _lightStyleUri = 'asset://assets/finland-map-style.json';
  static const _darkStyleUri = 'asset://assets/finland-map-dark-style.json';
  static const _activeArchiveFile = 'active-finland-map.txt';
  static const _legacyRoutingPbfFile = 'active-routing.osm.pbf';
  static const _routingGraphDirectory = 'offline-routing-graphs';
  static const _savedMarkersFile = 'saved-map-markers.json';
  static const _overlayPresetsFile = 'map-overlay-presets.json';
  static const _androidMapImportChannel = MethodChannel(
    'map_takeover/android_map_import',
  );
  static const _locationStatusChannel = MethodChannel(
    'map_takeover/location_status',
  );
  static const _locationStatusEvents = EventChannel(
    'map_takeover/location_status_events',
  );

  final _mapController = MapController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  StreamSubscription<dynamic>? _locationStatusSubscription;
  StreamSubscription<Position>? _positionSubscription;
  vector.Style? _style;
  Map<String, Object?>? _styleDocument;
  MbTilesVectorTileProvider? _archive;
  GeoPackageCatalog? _geoPackage;
  String? _archivePath;
  String? _archiveName;
  String? _error;
  String? _loadingMessage;
  bool _isLoading = true;
  bool _isLocating = false;
  bool _isMapReady = false;
  bool _useEnhancedLocation = false;
  bool _showDirectionLine = true;
  double _directionLineLength = 42;
  double _directionLineWidth = 2;
  bool _hasAskedAboutLocation = false;
  List<_SavedMapMarker> _savedMarkers = const [];
  late Future<void> _savedMarkersLoad;
  Set<String> _visibleVectorLayers = const {};
  List<MbTilesLayerFilterOption> _vectorLayerFilterOptions = const [];
  List<MbTilesFeatureFilterOption> _featureFilterOptions = const [];
  Set<String> _enabledFeatureFilterIds = const {};
  GeoPackageMapFilter? _geoPackageFilter;
  List<GeoPackageOverlayPreset> _overlayPresets = const [];
  Position? _currentPosition;
  bool _hasRoutingData = false;
  String? _routingMessage;
  _ActiveRoute? _activeRoute;
  _DeviceLocationStatus? _deviceLocationStatus;
  int _styleRequest = 0;

  bool get _isDark => widget.themeMode == ThemeMode.dark;

  @override
  void initState() {
    super.initState();
    _savedMarkersLoad = _restoreSavedMarkers();
    unawaited(_restoreSavedMap());
    unawaited(_restoreOverlayPresets());
    unawaited(_restoreRoutingData());
  }

  List<GeoPackageOverlayPreset> get _activeOverlayPresets {
    final signature = _geoPackage?.fileSignature;
    if (signature == null) return const [];
    return _overlayPresets
        .where((preset) => preset.mapSignature == signature)
        .toList();
  }

  Set<String> _initialVisibleVectorLayers(
    vector.Theme theme,
    List<MbTilesLayerFilterOption> options,
  ) {
    if (options.isNotEmpty) return {for (final option in options) option.id};
    return theme.referencedSourceLayers[_sourceId] ?? const {};
  }

  Set<String> _initialFeatureFilters(
    List<MbTilesFeatureFilterOption> options,
  ) => {for (final option in options) option.id};

  List<_SavedMapMarker> get _activeSavedMarkers => _savedMarkers
      .where((marker) => marker.mapPath == _archivePath)
      .toList(growable: false);

  Future<void> _restoreSavedMarkers() async {
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final file = File(p.join(supportDirectory.path, _savedMarkersFile));
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) {
        throw const FormatException('Saved map markers are invalid.');
      }
      final markers = decoded
          .map(_SavedMapMarker.fromJson)
          .toList(growable: false);
      if (mounted) setState(() => _savedMarkers = markers);
    } on Exception catch (error) {
      _showLocationMessage('Could not load saved map markers: $error');
    }
  }

  Future<void> _persistSavedMarkers(List<_SavedMapMarker> markers) async {
    final supportDirectory = await getApplicationSupportDirectory();
    final file = File(p.join(supportDirectory.path, _savedMarkersFile));
    await file.writeAsString(
      jsonEncode(markers.map((marker) => marker.toJson()).toList()),
      flush: true,
    );
  }

  Future<void> _showMapPointActions(LatLng point) async {
    final coordinates = _formatLatLon(point);
    final mgrs = Mgrs.forward([point.longitude, point.latitude], 5);
    final result = await showDialog<_MapPointActionResult>(
      context: context,
      useRootNavigator: true,
      builder: (_) =>
          _MapPointActionsDialog(coordinates: coordinates, mgrs: mgrs),
    );
    if (!mounted || result == null) return;
    if (result.action == _MapPointAction.copyLatLon) {
      await _copyCoordinates(coordinates, label: 'Latitude/longitude copied');
      return;
    }
    if (result.action == _MapPointAction.copyMgrs) {
      await _copyCoordinates(mgrs, label: 'MGRS copied');
      return;
    }
    if (result.action == _MapPointAction.routeCar ||
        result.action == _MapPointAction.routeBicycle) {
      await _startRoute(
        point,
        result.action == _MapPointAction.routeCar
            ? VehicleProfile.car
            : VehicleProfile.bicycle,
      );
      return;
    }
    final trimmedName = result.name.trim();
    if (trimmedName.isEmpty) {
      _showLocationMessage('Enter a name for this map marker.');
      return;
    }
    final mapPath = _archivePath;
    if (mapPath == null) return;
    final marker = _SavedMapMarker(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: trimmedName,
      description: result.description.trim(),
      latitude: point.latitude,
      longitude: point.longitude,
      mapPath: mapPath,
    );
    final updated = [..._savedMarkers, marker];
    try {
      await _persistSavedMarkers(updated);
    } on Exception catch (error) {
      _showLocationMessage('Could not save map marker: $error');
      return;
    }
    if (mounted) setState(() => _savedMarkers = updated);
  }

  Future<void> _restoreRoutingData() async {
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final storage = LocalFileStorage(
        directory: p.join(supportDirectory.path, _routingGraphDirectory),
      );
      var exists = true;
      for (final profileName in routingBundleProfiles) {
        final profile = VehicleProfile.all[profileName]!;
        if (!await storage.exists(
          routingBundleGraphId,
          profile: profile,
        )) {
          exists = false;
          break;
        }
      }
      if (mounted) setState(() => _hasRoutingData = exists);
    } on Exception catch (error) {
      _showLocationMessage('Could not check offline routing data: $error');
    }
  }

  Future<bool> _importRoutingData() async {
    String? stagedBundlePath;
    Directory? stagedGraphDirectory;
    try {
      String sourceName;
      String? sourcePath;
      String? sourceUri;
      int? sourceSizeBytes;
      if (Platform.isAndroid) {
        final selection = await _androidMapImportChannel
            .invokeMapMethod<String, Object?>('pickMapFile');
        if (!mounted || selection == null) return false;
        sourceName = selection['name'] as String? ?? '';
        sourceUri = selection['uri'] as String?;
        final size = selection['sizeBytes'];
        sourceSizeBytes = size is num && size > 0 ? size.toInt() : null;
        if (sourceName.isEmpty || sourceUri == null) {
          throw const FormatException(
            'The selected routing file did not include a readable URI.',
          );
        }
      } else {
        final selection = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: const ['zip'],
        );
        if (!mounted || selection == null) return false;
        sourcePath = selection.path;
        sourceName = selection.name;
        if (sourcePath == null) {
          throw const FormatException('The selected file could not be opened.');
        }
      }
      if (p.extension(sourceName).toLowerCase() != '.zip') {
        throw const FormatException(
          'Choose a prebuilt routing bundle .zip created on a computer.',
        );
      }

      final supportDirectory = await getApplicationSupportDirectory();
      if (Platform.isAndroid && sourceSizeBytes != null) {
        final availableBytes = await _androidMapImportChannel.invokeMethod<int>(
          'availableStorageBytes',
        );
        if (availableBytes != null &&
            availableBytes < sourceSizeBytes * 2) {
          throw FormatException(
            'Not enough free device storage to copy and extract this routing '
            'bundle. The file is about ${_formatStorageSize(sourceSizeBytes)} '
            'and '
            'only ${_formatStorageSize(availableBytes)} is available.',
          );
        }
      }
      stagedBundlePath = p.join(
        supportDirectory.path,
        'routing-bundle.zip.part',
      );
      final stagedBundleFile = File(stagedBundlePath);
      final graphDirectory = Directory(
        p.join(supportDirectory.path, _routingGraphDirectory),
      );
      stagedGraphDirectory = Directory('${graphDirectory.path}.part');
      final backupGraphDirectory = Directory(
        '${graphDirectory.path}.previous',
      );
      if (await stagedGraphDirectory.exists()) {
        await stagedGraphDirectory.delete(recursive: true);
      }
      if (mounted) {
        setState(() => _routingMessage = 'Copying routing bundle…');
      }
      try {
        if (sourceUri != null) {
          await _androidMapImportChannel.invokeMethod<void>('copyMapFile', {
            'uri': sourceUri,
            'destination': stagedBundlePath,
          });
        } else {
          await File(sourcePath!).copy(stagedBundlePath);
        }
        if (mounted) {
          setState(() => _routingMessage = 'Installing prebuilt route graphs…');
        }
        final regionName = await compute(
          extractRoutingBundle,
          RoutingBundleImportRequest(
            archivePath: stagedBundlePath,
            stagingDirectoryPath: stagedGraphDirectory.path,
          ),
        );
        if (await backupGraphDirectory.exists()) {
          await backupGraphDirectory.delete(recursive: true);
        }
        final hadPreviousGraphs = await graphDirectory.exists();
        if (hadPreviousGraphs) {
          await graphDirectory.rename(backupGraphDirectory.path);
        }
        try {
          await stagedGraphDirectory.rename(graphDirectory.path);
        } on Exception {
          if (hadPreviousGraphs && await backupGraphDirectory.exists()) {
            await backupGraphDirectory.rename(graphDirectory.path);
          }
          rethrow;
        }
        if (await backupGraphDirectory.exists()) {
          await backupGraphDirectory.delete(recursive: true);
        }
        if (!await LocalFileStorage(
          directory: graphDirectory.path,
        ).exists(routingBundleGraphId, profile: VehicleProfile.car)) {
          throw const FormatException(
            'The installed routing bundle does not contain a usable car graph.',
          );
        }
        if (!mounted) return false;
        setState(() {
          _hasRoutingData = true;
          _activeRoute = null;
        });
        _showLocationMessage('$regionName routing graphs imported.');
        return true;
      } on Exception {
        rethrow;
      } finally {
        if (await stagedBundleFile.exists()) await stagedBundleFile.delete();
        if (!Platform.isAndroid) await FilePicker.clearTemporaryFiles();
      }
    } on Exception catch (error) {
      if (mounted) {
        _showLocationMessage('Could not import routing data: $error');
      }
      return false;
    } on Error catch (error) {
      if (mounted) {
        _showLocationMessage('Routing data import failed unexpectedly: $error');
      }
      return false;
    } finally {
      if (mounted) setState(() => _routingMessage = null);
      if (stagedBundlePath != null) {
        final bundleFile = File(stagedBundlePath);
        if (await bundleFile.exists()) await bundleFile.delete();
      }
      if (stagedGraphDirectory != null && await stagedGraphDirectory.exists()) {
        await stagedGraphDirectory.delete(recursive: true);
      }
    }
  }

  Future<void> _startRoute(LatLng destination, VehicleProfile profile) async {
    if (_currentPosition == null) await _locateMe();
    if (!mounted) return;
    final position = _currentPosition;
    if (position == null) {
      _showLocationMessage('Get a GPS location before requesting a route.');
      return;
    }

    if (!_hasRoutingData) {
      final imported = await _importRoutingData();
      if (!imported || !mounted) return;
    }

    final supportDirectory = await getApplicationSupportDirectory();
    final storagePath = p.join(supportDirectory.path, _routingGraphDirectory);
    final storage = LocalFileStorage(directory: storagePath);
    try {
      if (!await storage.exists(routingBundleGraphId, profile: profile)) {
        throw StateError(
          'The imported routing bundle does not include a ${profile.name} graph.',
        );
      }
      if (mounted) {
        setState(() {
          _activeRoute = null;
          _routingMessage = 'Calculating route…';
        });
      }
      final latestPosition = _currentPosition ?? position;
      final routeStart = GeoCoordinate(
        lat: latestPosition.latitude,
        lon: latestPosition.longitude,
      );
      final routeEnd = GeoCoordinate(
        lat: destination.latitude,
        lon: destination.longitude,
      );
      final route = await AStarRouter(
        storage: storage,
        graphId: routingBundleGraphId,
        profile: profile,
        maxSnapMeters: 1000,
      ).findRoute(routeStart, routeEnd);
      if (!mounted) return;
      if (!route.found) {
        _showLocationMessage(
          'No ${profile.name} route was found. Check that the imported '
          'routing region covers both points and supports this travel mode.',
        );
        return;
      }
      setState(() {
        _activeRoute = _ActiveRoute(
          route: route,
          profile: profile,
          instructions: buildRouteInstructions(route.geometry),
          mapPoints: route.geometry
              .map((point) => LatLng(point.lat, point.lon))
              .toList(growable: false),
          progressMeters: 0,
        );
      });
      _scaffoldKey.currentState?.closeDrawer();
    } on Exception catch (error) {
      if (mounted) _showLocationMessage('Could not calculate route: $error');
    } on Error catch (error) {
      if (mounted) {
        _showLocationMessage('Route calculation failed unexpectedly: $error');
      }
    } finally {
      if (mounted) setState(() => _routingMessage = null);
    }
  }

  void _updateRouteProgress(Position position) {
    final activeRoute = _activeRoute;
    if (activeRoute == null) return;
    final progress = routeProgressMeters(
      activeRoute.route.geometry,
      GeoCoordinate(lat: position.latitude, lon: position.longitude),
    );
    if ((progress - activeRoute.progressMeters).abs() < 3) return;
    setState(() {
      _activeRoute = activeRoute.copyWith(
        progressMeters: math.max(activeRoute.progressMeters, progress),
      );
    });
  }

  Future<void> _unloadRoutingData() async {
    if (!_hasRoutingData || _routingMessage != null) return;
    final unload = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove routing data?'),
        content: const Text(
          'The imported prebuilt car and bicycle routing graphs will be '
          'removed. Your display map will not be affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove routing data'),
          ),
        ],
      ),
    );
    if (!mounted || unload != true) return;
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final legacyPbfFile = File(
        p.join(supportDirectory.path, _legacyRoutingPbfFile),
      );
      if (await legacyPbfFile.exists()) await legacyPbfFile.delete();
      final graphDirectory = Directory(
        p.join(supportDirectory.path, _routingGraphDirectory),
      );
      if (await graphDirectory.exists()) {
        await graphDirectory.delete(recursive: true);
      }
      setState(() {
        _hasRoutingData = false;
        _activeRoute = null;
      });
      _scaffoldKey.currentState?.closeDrawer();
      _showLocationMessage('Routing data removed.');
    } on Exception catch (error) {
      _showLocationMessage('Could not remove routing data: $error');
    }
  }

  Future<void> _showSavedMarker(_SavedMapMarker marker) async {
    final coordinates = _formatLatLon(
      LatLng(marker.latitude, marker.longitude),
    );
    final mgrs = Mgrs.forward([marker.longitude, marker.latitude], 5);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(marker.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (marker.description.trim().isNotEmpty) ...[
              Text(marker.description),
              const SizedBox(height: 12),
            ],
            Text('Latitude, longitude\n$coordinates'),
            const SizedBox(height: 12),
            Text('MGRS\n$mgrs'),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _copyCoordinates(
              coordinates,
              label: 'Latitude/longitude copied',
            ),
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Copy lat/lon'),
          ),
          FilledButton.tonalIcon(
            onPressed: () => _copyCoordinates(mgrs, label: 'MGRS copied'),
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Copy MGRS'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _openSavedPoint(_SavedMapMarker marker) {
    _scaffoldKey.currentState?.closeDrawer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_archivePath == marker.mapPath && _isMapReady) {
        _mapController.move(
          LatLng(marker.latitude, marker.longitude),
          math.max(15, _mapController.camera.zoom),
        );
      }
      unawaited(_showSavedMarker(marker));
    });
  }

  Future<void> _copyCoordinates(String value, {required String label}) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) _showLocationMessage(label);
  }

  Future<void> _restoreOverlayPresets() async {
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final file = File(p.join(supportDirectory.path, _overlayPresetsFile));
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) {
        throw const FormatException('Saved map overlay presets are invalid.');
      }
      final presets = decoded
          .map(GeoPackageOverlayPreset.fromJson)
          .toList(growable: false);
      if (!mounted) return;
      setState(() => _overlayPresets = presets);
    } on FormatException catch (error) {
      _showLocationMessage('Could not load saved map overlays: $error');
    } on FileSystemException catch (error) {
      _showLocationMessage('Could not load saved map overlays: $error');
    } on Exception catch (error) {
      _showLocationMessage('Could not load saved map overlays: $error');
    }
  }

  Future<void> _persistOverlayPresets(
    List<GeoPackageOverlayPreset> presets,
  ) async {
    final supportDirectory = await getApplicationSupportDirectory();
    final file = File(p.join(supportDirectory.path, _overlayPresetsFile));
    await file.writeAsString(
      jsonEncode(presets.map((preset) => preset.toJson()).toList()),
      flush: true,
    );
  }

  Future<void> _saveOverlayPreset() async {
    final catalog = _geoPackage;
    final filter = _geoPackageFilter;
    if (catalog == null || filter == null) return;
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save overlay preset'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Preset name',
            hintText: 'e.g. Transport and services',
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || name == null) return;
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      _showLocationMessage('Enter a name for this overlay preset.');
      return;
    }

    final updated = _overlayPresets
        .where(
          (preset) =>
              preset.mapSignature != catalog.fileSignature ||
              preset.name.toLowerCase() != trimmedName.toLowerCase(),
        )
        .toList();
    updated.add(
      GeoPackageOverlayPreset(
        name: trimmedName,
        mapSignature: catalog.fileSignature,
        filter: filter,
      ),
    );
    try {
      await _persistOverlayPresets(updated);
    } on FileSystemException catch (error) {
      if (mounted) {
        _showLocationMessage('Could not save overlay preset: $error');
      }
      return;
    } on Exception catch (error) {
      if (mounted) {
        _showLocationMessage('Could not save overlay preset: $error');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _overlayPresets = updated);
    _showLocationMessage('Saved "$trimmedName" overlay preset.');
  }

  Future<void> _deleteOverlayPreset(GeoPackageOverlayPreset preset) async {
    final updated = _overlayPresets.where((saved) => saved != preset).toList();
    try {
      await _persistOverlayPresets(updated);
    } on FileSystemException catch (error) {
      if (mounted) {
        _showLocationMessage('Could not delete overlay preset: $error');
      }
      return;
    } on Exception catch (error) {
      if (mounted) {
        _showLocationMessage('Could not delete overlay preset: $error');
      }
      return;
    }
    if (mounted) setState(() => _overlayPresets = updated);
  }

  void _applyOverlayPreset(GeoPackageOverlayPreset preset) {
    if (_geoPackage?.fileSignature != preset.mapSignature) return;
    setState(() => _geoPackageFilter = preset.filter);
    _scaffoldKey.currentState?.closeDrawer();
    _showLocationMessage('Applied "${preset.name}" overlay preset.');
  }

  void _openGeoPackageOverlaySelector() {
    final catalog = _geoPackage;
    final filter = _geoPackageFilter;
    if (catalog == null || filter == null) return;
    _scaffoldKey.currentState?.closeDrawer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_showGeoPackageOverlaySheet(catalog, filter));
    });
  }

  Future<void> _showGeoPackageOverlaySheet(
    GeoPackageCatalog catalog,
    GeoPackageMapFilter filter,
  ) async {
    final updatedFilter = await _showGeoPackageLayerFilter(
      context,
      catalog,
      filter,
    );
    if (updatedFilter != null && mounted) {
      setState(() => _geoPackageFilter = updatedFilter);
    }
  }

  @override
  void didUpdateWidget(covariant FinlandMapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.themeMode != widget.themeMode &&
        !_isLoading &&
        _archive != null) {
      unawaited(_reloadStyleForTheme());
    }
  }

  @override
  void dispose() {
    unawaited(_locationStatusSubscription?.cancel());
    unawaited(_positionSubscription?.cancel());
    _style?.dispose();
    super.dispose();
  }

  Future<void> _openMapFile() async {
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      _error = null;
      _loadingMessage = 'Opening map file…';
    });
    _styleRequest++;

    String? archivePath;
    MbTilesVectorTileProvider? newArchive;
    vector.Style? newStyle;
    Map<String, Object?>? newStyleDocument;
    GeoPackageCatalog? newGeoPackage;
    try {
      await _savedMarkersLoad;
      if (!mounted) return;
      String sourceName;
      String? sourcePath;
      String? sourceUri;
      int? sourceSizeBytes;
      if (Platform.isAndroid) {
        final selection = await _androidMapImportChannel
            .invokeMapMethod<String, Object?>('pickMapFile');
        if (!mounted || selection == null) return;
        sourceName = selection['name'] as String? ?? '';
        sourceUri = selection['uri'] as String?;
        final size = selection['sizeBytes'];
        sourceSizeBytes = size is num && size > 0 ? size.toInt() : null;
        if (sourceName.isEmpty || sourceUri == null) {
          throw const FormatException(
            'The selected map did not include a readable name and URI.',
          );
        }
      } else {
        final selection = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: const ['mbtiles', 'gpkg'],
        );
        if (!mounted || selection == null) return;
        sourcePath = selection.path;
        sourceName = selection.name;
        if (sourcePath == null) {
          throw const FormatException('The selected file could not be opened.');
        }
      }
      final extension = p.extension(sourceName).toLowerCase();
      if (extension != '.mbtiles' && extension != '.gpkg') {
        throw const FormatException(
          'Choose a vector MBTiles (.mbtiles) or GeoPackage (.gpkg) map.',
        );
      }

      final supportDirectory = await getApplicationSupportDirectory();
      if (Platform.isAndroid && sourceSizeBytes != null) {
        final availableBytes = await _androidMapImportChannel.invokeMethod<int>(
          'availableStorageBytes',
        );
        if (availableBytes != null && availableBytes < sourceSizeBytes) {
          throw FormatException(
            'Not enough free device storage to import this map. '
            'The file is about ${_formatStorageSize(sourceSizeBytes)} and '
            'only ${_formatStorageSize(availableBytes)} is available. '
            'Free more internal storage and try again. GeoPackages also need '
            'additional space for their search and spatial index.',
          );
        }
      }
      final archiveName =
          'finland-map-${DateTime.now().microsecondsSinceEpoch}$extension';
      archivePath = p.join(supportDirectory.path, archiveName);
      final stagingPath = '$archivePath.part';
      final stagingFile = File(stagingPath);

      try {
        if (mounted) {
          setState(() => _loadingMessage = 'Copying map into offline storage…');
        }
        if (sourceUri != null) {
          await _androidMapImportChannel.invokeMethod<void>('copyMapFile', {
            'uri': sourceUri,
            'destination': stagingPath,
          });
        } else {
          await File(sourcePath!).copy(stagingPath);
        }
        await stagingFile.rename(archivePath);
      } on Exception {
        if (await stagingFile.exists()) {
          await stagingFile.delete();
        }
        rethrow;
      } finally {
        if (!Platform.isAndroid) {
          await FilePicker.clearTemporaryFiles();
        }
      }

      if (extension == '.gpkg') {
        newGeoPackage = await openGeoPackage(archivePath);
        if (mounted) {
          setState(() => _loadingMessage = 'Preparing local map search index…');
        }
        await prepareGeoPackageIndex(newGeoPackage);
      } else {
        final (loadedStyle, openedArchive, styleDocument) = await _createStyle(
          archivePath,
          darkMode: _isDark,
        );
        newStyle = loadedStyle;
        newArchive = openedArchive;
        newStyleDocument = styleDocument;
      }
      if (!mounted) {
        newStyle?.dispose();
        newArchive?.dispose();
        final copiedMap = File(archivePath);
        if (await copiedMap.exists()) await copiedMap.delete();
        final indexFiles = [
          File('$archivePath.spatial.sqlite'),
          File('$archivePath.spatial.sqlite.building'),
        ];
        for (final indexFile in indexFiles) {
          if (await indexFile.exists()) await indexFile.delete();
        }
        return;
      }
      await File(p.join(supportDirectory.path, _activeArchiveFile))
          .writeAsString(archiveName, flush: true);

      final filterOptions = newArchive == null
          ? const <MbTilesLayerFilterOption>[]
          : parseMbTilesLayerFilterOptions(newArchive.metadata.values['json']);
      final featureFilterOptions = newArchive == null
          ? const <MbTilesFeatureFilterOption>[]
          : parseMbTilesFeatureFilterOptions(
              newArchive.metadata.values['json'],
            );
      final visibleVectorLayers = newArchive == null
          ? const <String>{}
          : _initialVisibleVectorLayers(newStyle!.theme, filterOptions);
      final previousStyle = _style;
      final previousArchive = _archive;
      setState(() {
        _style = newStyle;
        _styleDocument = newStyleDocument;
        _archive = newArchive;
        _geoPackage = newGeoPackage;
        _geoPackageFilter = newGeoPackage == null
            ? null
            : GeoPackageMapFilter.all(newGeoPackage.layers);
        _vectorLayerFilterOptions = filterOptions;
        _featureFilterOptions = featureFilterOptions;
        _enabledFeatureFilterIds = _initialFeatureFilters(featureFilterOptions);
        _visibleVectorLayers = visibleVectorLayers;
        _archivePath = archivePath;
        _archiveName = p.basename(sourceName);
        _error = null;
        _isMapReady = false;
      });
      previousStyle?.dispose();
      previousArchive?.dispose();
      newStyle = null;
      newArchive = null;
      _hasAskedAboutLocation = false;
      await _askToEnableLocation();
    } on Exception catch (error) {
      newStyle?.dispose();
      newArchive?.dispose();
      if (archivePath != null && archivePath != _archivePath) {
        final copiedMap = File(archivePath);
        if (await copiedMap.exists()) await copiedMap.delete();
        final indexFiles = [
          File('$archivePath.spatial.sqlite'),
          File('$archivePath.spatial.sqlite.building'),
        ];
        for (final indexFile in indexFiles) {
          if (await indexFile.exists()) await indexFile.delete();
        }
      }
      if (mounted) {
        setState(() {
          _error = 'Could not open this offline map: $error';
          _loadingMessage = null;
        });
        if (_style != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(_error!)));
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadingMessage = null;
        });
      }
    }
  }

  Future<void> _restoreSavedMap() async {
    try {
      await _savedMarkersLoad;
      final supportDirectory = await getApplicationSupportDirectory();
      final marker = File(p.join(supportDirectory.path, _activeArchiveFile));
      if (!await marker.exists()) {
        await _removeStaleArchives(supportDirectory, '');
        return;
      }

      final archiveName = (await marker.readAsString()).trim();
      if (archiveName.isEmpty || p.basename(archiveName) != archiveName) {
        throw const FormatException('The saved map reference is invalid.');
      }

      final archivePath = p.join(supportDirectory.path, archiveName);
      if (!await File(archivePath).exists()) {
        throw const FileSystemException(
          'The saved offline map archive is missing.',
        );
      }

      vector.Style? style;
      MbTilesVectorTileProvider? archive;
      Map<String, Object?>? styleDocument;
      GeoPackageCatalog? geoPackage;
      if (p.extension(archiveName).toLowerCase() == '.gpkg') {
        setState(() => _loadingMessage = 'Preparing local map search index…');
        geoPackage = await openGeoPackage(archivePath);
        await prepareGeoPackageIndex(geoPackage);
      } else {
        final loaded = await _createStyle(archivePath, darkMode: _isDark);
        style = loaded.$1;
        archive = loaded.$2;
        styleDocument = loaded.$3;
      }
      if (!mounted) {
        style?.dispose();
        archive?.dispose();
        return;
      }
      final filterOptions = archive == null
          ? const <MbTilesLayerFilterOption>[]
          : parseMbTilesLayerFilterOptions(archive.metadata.values['json']);
      final featureFilterOptions = archive == null
          ? const <MbTilesFeatureFilterOption>[]
          : parseMbTilesFeatureFilterOptions(archive.metadata.values['json']);
      final visibleVectorLayers = archive == null
          ? const <String>{}
          : _initialVisibleVectorLayers(style!.theme, filterOptions);
      setState(() {
        _style = style;
        _styleDocument = styleDocument;
        _archive = archive;
        _geoPackage = geoPackage;
        _geoPackageFilter = geoPackage == null
            ? null
            : GeoPackageMapFilter.all(geoPackage.layers);
        _vectorLayerFilterOptions = filterOptions;
        _featureFilterOptions = featureFilterOptions;
        _enabledFeatureFilterIds = _initialFeatureFilters(featureFilterOptions);
        _visibleVectorLayers = visibleVectorLayers;
        _archivePath = archivePath;
        _archiveName = archiveName;
        _error = null;
      });
      await _removeStaleArchives(supportDirectory, archivePath);
      await _askToEnableLocation();
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Could not restore the saved offline map: $error';
        });
        if (_style != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(_error!)));
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<(vector.Style, MbTilesVectorTileProvider, Map<String, Object?>)>
  _createStyle(String archivePath, {required bool darkMode}) async {
    final archive = await MbTilesVectorTileProvider.open(
      archivePath,
      logger: const vector.Logger.console(),
    );
    if (!archive.metadata.isVector) {
      archive.dispose();
      throw const FormatException(
        'This archive does not contain vector map tiles.',
      );
    }

    try {
      final styleAsset = darkMode
          ? 'assets/finland-map-dark-style.json'
          : 'assets/finland-map-style.json';
      final styleDocument = (jsonDecode(
        await rootBundle.loadString(styleAsset),
      ) as Map).cast<String, Object?>();
      final style = await vector.StyleReader(
        uri: darkMode ? _darkStyleUri : _lightStyleUri,
        resolveProvider: (sourceId) async {
          return sourceId == _sourceId ? archive : null;
        },
      ).read();
      return (style, archive, styleDocument);
    } on Exception {
      archive.dispose();
      rethrow;
    }
  }

  Future<void> _reloadStyleForTheme() async {
    final archivePath = _archivePath;
    if (archivePath == null) return;
    final request = ++_styleRequest;

    try {
      final (style, archive, styleDocument) = await _createStyle(
        archivePath,
        darkMode: _isDark,
      );
      if (!mounted || request != _styleRequest) {
        style.dispose();
        return;
      }

      final previousStyle = _style;
      setState(() {
        _style = style;
        _styleDocument = styleDocument;
        _archive = archive;
      });
      previousStyle?.dispose();
    } on Exception catch (error) {
      if (mounted && request == _styleRequest) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not update the map appearance: $error'),
          ),
        );
      }
    }
  }

  Future<void> _locateMe() async {
    if (_isLocating) return;
    setState(() => _isLocating = true);

    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showLocationMessage(
          'Turn on your device location service to find your position.',
          actionLabel: 'Settings',
          onAction: () => unawaited(Geolocator.openLocationSettings()),
        );
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        _showLocationMessage(
          'Location permission is needed to show your position on the map.',
        );
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        _showLocationMessage(
          'Allow location access for Offline Maps in your device settings.',
          actionLabel: 'Settings',
          onAction: () => unawaited(Geolocator.openAppSettings()),
        );
        return;
      }

      _startLocationStatusUpdates();
      final position = await Geolocator.getCurrentPosition(
        locationSettings: _locationSettings(
          timeLimit: const Duration(seconds: 30),
        ),
      );
      if (!mounted) return;

      setState(() => _currentPosition = position);
      _startPositionTracking();
      final maxZoom = _archive == null
          ? 20.0
          : math.max(20.0, _archive!.maximumZoom.toDouble());
      final zoom = math.min(17.0, maxZoom);
      _mapController.move(LatLng(position.latitude, position.longitude), zoom);
      if (position.accuracy > 100) {
        _showLocationMessage(
          'Location accuracy is about ${position.accuracy.round()} m. '
          'Move outdoors for a stronger GPS signal.',
        );
      }
    } on TimeoutException {
      _showLocationMessage(
        'GPS is taking too long to get a fix. Try again where the sky is visible.',
      );
    } on LocationServiceDisabledException {
      _showLocationMessage(
        'Turn on your device location service to find your position.',
      );
    } on PermissionDeniedException {
      _showLocationMessage(
        'Location permission is needed to show your position on the map.',
      );
    } on Exception catch (error) {
      _showLocationMessage('Could not get your GPS location: $error');
    } finally {
      if (mounted) setState(() => _isLocating = false);
    }
  }

  LocationSettings _locationSettings({Duration? timeLimit}) {
    final accuracy = _useEnhancedLocation
        ? LocationAccuracy.bestForNavigation
        : LocationAccuracy.high;
    if (Platform.isAndroid) {
      return AndroidSettings(
        accuracy: accuracy,
        distanceFilter: 0,
        intervalDuration: const Duration(seconds: 1),
        forceLocationManager: !_useEnhancedLocation,
        timeLimit: timeLimit,
      );
    }
    return LocationSettings(
      accuracy: accuracy,
      distanceFilter: 0,
      timeLimit: timeLimit,
    );
  }

  Future<void> _askToEnableLocation() async {
    if (_hasAskedAboutLocation || !mounted) return;
    _hasAskedAboutLocation = true;
    final enable = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Enable device location?'),
        content: const Text(
          'Use your device GPS to show your position and direction on this map? '
          'You can enable it later with the location button.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(true),
            icon: const Icon(Icons.my_location_rounded),
            label: const Text('Enable location'),
          ),
        ],
      ),
    );
    if (mounted && enable == true) await _locateMe();
  }

  Future<void> _toggleEnhancedLocation(bool enabled) async {
    setState(() => _useEnhancedLocation = enabled);
    final previousSubscription = _positionSubscription;
    _positionSubscription = null;
    await previousSubscription?.cancel();
    if (!mounted || _currentPosition == null) return;
    _startPositionTracking();
  }

  Future<void> _unloadMap() async {
    if (_isLoading || (_archive == null && _geoPackage == null)) return;
    final unload = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unload this map?'),
        content: const Text(
          'The imported map and its local search index will be removed from '
          'this device. You can load the original file again later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Unload map'),
          ),
        ],
      ),
    );
    if (!mounted || unload != true) return;

    final archivePath = _archivePath;
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final marker = File(p.join(supportDirectory.path, _activeArchiveFile));
      if (await marker.exists()) await marker.delete();
    } on Exception catch (error) {
      _showLocationMessage('Could not clear the saved map selection: $error');
      return;
    }

    await _positionSubscription?.cancel();
    await _locationStatusSubscription?.cancel();
    _positionSubscription = null;
    _locationStatusSubscription = null;
    final style = _style;
    final archive = _archive;
    _style = null;
    _archive = null;
    _styleRequest++;
    style?.dispose();
    archive?.dispose();
    setState(() {
      _styleDocument = null;
      _geoPackage = null;
      _geoPackageFilter = null;
      _archivePath = null;
      _archiveName = null;
      _currentPosition = null;
      _deviceLocationStatus = null;
      _activeRoute = null;
      _isMapReady = false;
      _visibleVectorLayers = const {};
      _vectorLayerFilterOptions = const [];
      _featureFilterOptions = const [];
      _enabledFeatureFilterIds = const {};
    });
    final remainingMarkers = _savedMarkers
        .where((marker) => marker.mapPath != archivePath)
        .toList(growable: false);
    try {
      await _persistSavedMarkers(remainingMarkers);
      if (mounted) setState(() => _savedMarkers = remainingMarkers);
    } on Exception catch (error) {
      _showLocationMessage(
        'Could not remove saved markers for this map: $error',
      );
    }
    _scaffoldKey.currentState?.closeDrawer();

    if (archivePath != null) {
      try {
        for (final file in [
          File(archivePath),
          File('$archivePath.spatial.sqlite'),
          File('$archivePath.spatial.sqlite.building'),
        ]) {
          if (await file.exists()) await file.delete();
        }
      } on FileSystemException catch (error) {
        _showLocationMessage(
          'The map was unloaded, but some map files could not be removed: $error',
        );
        return;
      }
    }
    _showLocationMessage('Map unloaded.');
  }

  void _startLocationStatusUpdates() {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    _locationStatusSubscription ??= _locationStatusEvents
        .receiveBroadcastStream()
        .listen(
          _onDeviceLocationStatus,
          onError: (Object error) {
            _showLocationMessage('Could not read GPS status: $error');
          },
        );
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_enableSatelliteStatus());
    }
  }

  Future<void> _enableSatelliteStatus() async {
    try {
      await _locationStatusChannel.invokeMethod<void>('start');
    } on PlatformException catch (error) {
      _showLocationMessage('Could not start GPS satellite tracking: $error');
    }
  }

  void _onDeviceLocationStatus(dynamic event) {
    if (event is! Map<Object?, Object?>) return;
    final heading = event['headingDegrees'];
    final used = event['satellitesUsed'];
    final visible = event['satellitesVisible'];
    final cn0 = event['averageCn0DbHz'];
    final available = event['satellitesAvailable'];
    if (!mounted) return;
    setState(() {
      _deviceLocationStatus = _DeviceLocationStatus(
        headingDegrees: heading is num ? heading.toDouble() : null,
        satellitesUsed: used is num ? used.toInt() : null,
        satellitesVisible: visible is num ? visible.toInt() : null,
        averageCn0DbHz: cn0 is num ? cn0.toDouble() : null,
        satellitesAvailable: available is bool ? available : null,
      );
    });
  }

  void _startPositionTracking() {
    if (_positionSubscription != null) return;
    _positionSubscription =
        Geolocator.getPositionStream(locationSettings: _locationSettings())
            .listen(
              (position) {
                if (mounted) {
                  setState(() => _currentPosition = position);
                  _updateRouteProgress(position);
                }
              },
              onError: (Object error) {
                _showLocationMessage('Live GPS updates stopped: $error');
                _positionSubscription = null;
              },
            );
  }

  void _showLocationMessage(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: actionLabel == null || onAction == null
              ? null
              : SnackBarAction(label: actionLabel, onPressed: onAction),
        ),
      );
  }

  Future<void> _removeStaleArchives(
    Directory supportDirectory,
    String activeArchivePath,
  ) async {
    final activeFiles = {
      activeArchivePath,
      if (p.extension(activeArchivePath).toLowerCase() == '.gpkg')
        '$activeArchivePath.spatial.sqlite',
      if (p.extension(activeArchivePath).toLowerCase() == '.gpkg')
        '$activeArchivePath.spatial.sqlite.building',
    };
    await for (final entity in supportDirectory.list()) {
      if (entity is! File || activeFiles.contains(entity.path)) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('finland-map-') &&
          (name.endsWith('.mbtiles') ||
              name.endsWith('.gpkg') ||
              name.endsWith('.mbtiles.part') ||
              name.endsWith('.gpkg.part') ||
              name.endsWith('.gpkg.spatial.sqlite') ||
              name.endsWith('.gpkg.spatial.sqlite.building'))) {
        await entity.delete();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = _style;
    final archive = _archive;

    return Scaffold(
      key: _scaffoldKey,
      drawer: _AppDrawer(
        themeMode: widget.themeMode,
        onThemeModeChanged: widget.onThemeModeChanged,
        onCreditsSelected: widget.onCreditsSelected,
        hasMap: _archive != null || _geoPackage != null,
        useEnhancedLocation: _useEnhancedLocation,
        onEnhancedLocationChanged: _toggleEnhancedLocation,
        showDirectionLine: _showDirectionLine,
        onShowDirectionLineChanged: (enabled) =>
            setState(() => _showDirectionLine = enabled),
        directionLineLength: _directionLineLength,
        onDirectionLineLengthChanged: (value) =>
            setState(() => _directionLineLength = value),
        directionLineWidth: _directionLineWidth,
        onDirectionLineWidthChanged: (value) =>
            setState(() => _directionLineWidth = value),
        onUnloadMap: _unloadMap,
        hasRoutingData: _hasRoutingData,
        onImportRoutingData: () {
          _scaffoldKey.currentState?.closeDrawer();
          unawaited(_importRoutingData());
        },
        onUnloadRoutingData: _unloadRoutingData,
        savedMarkers: _savedMarkers,
        onSavedPointSelected: _openSavedPoint,
        hasGeoPackage: _geoPackage != null,
        isMapReady: _isMapReady,
        vectorLayerFilterOptions: _vectorLayerFilterOptions,
        visibleVectorLayers: _visibleVectorLayers,
        featureFilterOptions: _featureFilterOptions,
        enabledFeatureFilterIds: _enabledFeatureFilterIds,
        onVectorLayerFilterChanged: (layerId, visible) {
          setState(() {
            final updated = {..._visibleVectorLayers};
            if (visible) {
              updated.add(layerId);
            } else {
              updated.remove(layerId);
            }
            _visibleVectorLayers = updated;
          });
        },
        onFeatureFilterChanged: (filterId, enabled) {
          setState(() {
            final updated = {..._enabledFeatureFilterIds};
            if (enabled) {
              updated.add(filterId);
            } else {
              updated.remove(filterId);
            }
            _enabledFeatureFilterIds = updated;
          });
        },
        overlayPresets: _activeOverlayPresets,
        onOpenOverlaySelector: _openGeoPackageOverlaySelector,
        onSaveOverlayPreset: _saveOverlayPreset,
        onApplyOverlayPreset: _applyOverlayPreset,
        onDeleteOverlayPreset: _deleteOverlayPreset,
      ),
      appBar: AppBar(
        title: const Text('Offline Maps'),
        actions: [
          if ((archive != null || _geoPackage != null) &&
              _archivePath != null &&
              _isMapReady)
            IconButton(
              key: const Key('offline_map_search_button'),
              onPressed: _openSearch,
              tooltip: 'Search offline map',
              icon: const Icon(Icons.search_rounded),
            ),
          IconButton(
            onPressed: widget.onCreditsSelected,
            tooltip: 'Credits & licenses',
            icon: const Icon(Icons.info_outline_rounded),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.tonalIcon(
              onPressed: _isLoading ? null : _openMapFile,
              icon: _isLoading
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.folder_open),
              label: Text(style == null ? 'Open map' : 'Change map'),
            ),
          ),
        ],
      ),
      bottomNavigationBar: _activeRoute == null
          ? null
          : _RouteNavigationBar(
              activeRoute: _activeRoute!,
              speedMetersPerSecond: _currentPosition?.speed ?? 0,
              onEndRoute: () => setState(() => _activeRoute = null),
            ),
      body: Stack(
        children: [
          SafeArea(
            top: false,
            child: style == null || archive == null
                ? _geoPackage == null
                      ? _EmptyMapState(
                          error: _error,
                          isLoading: _isLoading,
                          onOpenMap: _openMapFile,
                          loadingMessage: _loadingMessage,
                        )
                      : _GeoPackageMapView(
                          key: ValueKey(_geoPackage!.path),
                          controller: _mapController,
                          catalog: _geoPackage!,
                          archiveName:
                              _archiveName ?? p.basename(_geoPackage!.path),
                          position: _currentPosition,
                          locationStatus: _deviceLocationStatus,
                          savedMarkers: _activeSavedMarkers,
                          onLongPress: _showMapPointActions,
                          onSavedMarkerTap: _showSavedMarker,
                          isLocating: _isLocating,
                          onLocate: _locateMe,
                          isDark: _isDark,
                          showDirectionLine: _showDirectionLine,
                          directionLineLength: _directionLineLength,
                          directionLineWidth: _directionLineWidth,
                          routePoints: _activeRoute?.mapPoints ?? const [],
                          filter:
                              _geoPackageFilter ??
                              GeoPackageMapFilter.all(_geoPackage!.layers),
                          onFilterChanged: (filter) =>
                              setState(() => _geoPackageFilter = filter),
                          onMapReady: _setMapReady,
                        )
                : _OfflineMapView(
                    controller: _mapController,
                    style: style,
                    archive: archive,
                    archiveName: _archiveName ?? archive.metadata.name,
                    position: _currentPosition,
                    locationStatus: _deviceLocationStatus,
                    savedMarkers: _activeSavedMarkers,
                    onLongPress: _showMapPointActions,
                    onSavedMarkerTap: _showSavedMarker,
                    isLocating: _isLocating,
                    onLocate: _locateMe,
                    isDark: _isDark,
                    showDirectionLine: _showDirectionLine,
                    directionLineLength: _directionLineLength,
                    directionLineWidth: _directionLineWidth,
                    routePoints: _activeRoute?.mapPoints ?? const [],
                    visibleVectorLayers: _visibleVectorLayers,
                    styleDocument: _styleDocument!,
                    featureFilterOptions: _featureFilterOptions,
                    enabledFeatureFilterIds: _enabledFeatureFilterIds,
                    onMapReady: _setMapReady,
                  ),
          ),
          if (_routingMessage != null)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black26,
                child: Center(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(_routingMessage!),
                          const SizedBox(height: 8),
                          const Text(
                            'Large PBF files are scanned to find roads in the '
                            'route area. This may take several minutes.',
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openSearch() async {
    final archivePath = _archivePath;
    final archive = _archive;
    final geoPackage = _geoPackage;
    if (archivePath == null || !_isMapReady) return;
    final camera = _mapController.camera;
    final result = await Navigator.of(context).push<OfflineSearchResult>(
      MaterialPageRoute<OfflineSearchResult>(
        builder: (_) => OfflineMapSearchPage(
          onSearch: (query) => geoPackage != null
              ? searchGeoPackage(
                  catalog: geoPackage,
                  query: query,
                  filter:
                      _geoPackageFilter ??
                      GeoPackageMapFilter.all(geoPackage.layers),
                )
              : searchOfflineMap(
                  archivePath: archivePath,
                  query: query,
                  maximumZoom: archive!.maximumZoom,
                  visibleBounds: camera.visibleBounds,
                ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    _mapController.move(
      result.location,
      math.max(14.0, _mapController.camera.zoom),
    );
  }

  void _setMapReady() {
    if (mounted && !_isMapReady) setState(() => _isMapReady = true);
  }
}

String _formatStorageSize(int bytes) {
  final gibibytes = bytes / (1024 * 1024 * 1024);
  return '${gibibytes.toStringAsFixed(1)} GiB';
}

class _AppDrawer extends StatelessWidget {
  const _AppDrawer({
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.onCreditsSelected,
    required this.hasMap,
    required this.useEnhancedLocation,
    required this.onEnhancedLocationChanged,
    required this.showDirectionLine,
    required this.onShowDirectionLineChanged,
    required this.directionLineLength,
    required this.onDirectionLineLengthChanged,
    required this.directionLineWidth,
    required this.onDirectionLineWidthChanged,
    required this.onUnloadMap,
    required this.hasRoutingData,
    required this.onImportRoutingData,
    required this.onUnloadRoutingData,
    required this.savedMarkers,
    required this.onSavedPointSelected,
    required this.hasGeoPackage,
    required this.isMapReady,
    required this.vectorLayerFilterOptions,
    required this.visibleVectorLayers,
    required this.featureFilterOptions,
    required this.enabledFeatureFilterIds,
    required this.onVectorLayerFilterChanged,
    required this.onFeatureFilterChanged,
    required this.overlayPresets,
    required this.onOpenOverlaySelector,
    required this.onSaveOverlayPreset,
    required this.onApplyOverlayPreset,
    required this.onDeleteOverlayPreset,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final VoidCallback onCreditsSelected;
  final bool hasMap;
  final bool useEnhancedLocation;
  final ValueChanged<bool> onEnhancedLocationChanged;
  final bool showDirectionLine;
  final ValueChanged<bool> onShowDirectionLineChanged;
  final double directionLineLength;
  final ValueChanged<double> onDirectionLineLengthChanged;
  final double directionLineWidth;
  final ValueChanged<double> onDirectionLineWidthChanged;
  final VoidCallback onUnloadMap;
  final bool hasRoutingData;
  final VoidCallback onImportRoutingData;
  final VoidCallback onUnloadRoutingData;
  final List<_SavedMapMarker> savedMarkers;
  final ValueChanged<_SavedMapMarker> onSavedPointSelected;
  final bool hasGeoPackage;
  final bool isMapReady;
  final List<MbTilesLayerFilterOption> vectorLayerFilterOptions;
  final Set<String> visibleVectorLayers;
  final List<MbTilesFeatureFilterOption> featureFilterOptions;
  final Set<String> enabledFeatureFilterIds;
  final void Function(String layerId, bool visible) onVectorLayerFilterChanged;
  final void Function(String filterId, bool enabled) onFeatureFilterChanged;
  final List<GeoPackageOverlayPreset> overlayPresets;
  final VoidCallback onOpenOverlaySelector;
  final VoidCallback onSaveOverlayPreset;
  final ValueChanged<GeoPackageOverlayPreset> onApplyOverlayPreset;
  final ValueChanged<GeoPackageOverlayPreset> onDeleteOverlayPreset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = themeMode == ThemeMode.dark;

    return Drawer(
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: LinearGradient(
                    colors: [colors.primary, colors.tertiary],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.explore_rounded,
                        size: 36,
                        color: colors.onPrimary,
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'Offline Maps',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(
                              color: colors.onPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      Text(
                        'Finland maps, ready offline.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colors.onPrimary.withValues(alpha: 0.82),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'PREFERENCES',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            SwitchListTile(
              key: const Key('dark_mode_toggle'),
              value: isDark,
              onChanged: (enabled) => onThemeModeChanged(
                enabled ? ThemeMode.dark : ThemeMode.light,
              ),
              secondary: Icon(
                isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
              ),
              title: const Text('Dark mode'),
              subtitle: const Text('Change the map and app appearance'),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text('LOCATION & DIRECTION'),
            ),
            SwitchListTile(
              key: const Key('enhanced_location_toggle'),
              value: useEnhancedLocation,
              onChanged: onEnhancedLocationChanged,
              secondary: const Icon(Icons.public_rounded),
              title: const Text('Enhanced location'),
              subtitle: const Text(
                'Allow network-assisted location; may use mobile data',
              ),
            ),
            SwitchListTile(
              key: const Key('direction_line_toggle'),
              value: showDirectionLine,
              onChanged: onShowDirectionLineChanged,
              secondary: const Icon(Icons.navigation_rounded),
              title: const Text('Direction line'),
              subtitle: const Text('Show the direction you are facing'),
            ),
            if (showDirectionLine) ...[
              _MapIndicatorSlider(
                key: const Key('direction_line_length_slider'),
                label: 'Direction line length',
                value: directionLineLength,
                min: 24,
                max: 90,
                divisions: 11,
                valueLabel: '${directionLineLength.round()} px',
                onChanged: onDirectionLineLengthChanged,
              ),
              _MapIndicatorSlider(
                key: const Key('direction_line_width_slider'),
                label: 'Direction line width',
                value: directionLineWidth,
                min: 1,
                max: 4,
                divisions: 6,
                valueLabel: '${directionLineWidth.toStringAsFixed(1)} px',
                onChanged: onDirectionLineWidthChanged,
              ),
            ],
            const Divider(height: 28, indent: 20, endIndent: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'OFFLINE ROUTING',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            ListTile(
              key: const Key('import_routing_data_button'),
              leading: const Icon(Icons.alt_route_rounded),
              title: Text(
                hasRoutingData
                    ? 'Replace prebuilt routing data'
                    : 'Import prebuilt routing data',
              ),
              subtitle: const Text(
                'Select a routing bundle .zip generated on a computer',
              ),
              onTap: onImportRoutingData,
            ),
            if (hasRoutingData)
              ListTile(
                key: const Key('unload_routing_data_button'),
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('Remove routing data'),
                subtitle: const Text(
                  'Delete the imported car and bicycle route graphs',
                ),
                onTap: onUnloadRoutingData,
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Build a routing bundle from an OSM PBF on a computer, then '
                'import the .zip here. The phone calculates routes from the '
                'prepared regional graphs.',
              ),
            ),
            const Divider(height: 28, indent: 20, endIndent: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'SAVED POINTS',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            if (savedMarkers.isEmpty)
              const ListTile(
                leading: Icon(Icons.bookmark_border_rounded),
                title: Text('No saved points'),
                subtitle: Text('Long-press the map to save a named point'),
              )
            else
              for (final marker in savedMarkers)
                ListTile(
                  key: ValueKey('saved_point_${marker.id}'),
                  leading: const Icon(Icons.place_rounded),
                  title: Text(marker.name),
                  subtitle: Text(
                    marker.description.trim().isEmpty
                        ? _formatLatLon(
                            LatLng(marker.latitude, marker.longitude),
                          )
                        : marker.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => onSavedPointSelected(marker),
                ),
            if (hasMap)
              ListTile(
                key: const Key('unload_map_button'),
                leading: const Icon(Icons.eject_rounded),
                title: const Text('Unload map'),
                subtitle: const Text('Remove the active map from this device'),
                onTap: onUnloadMap,
              ),
            const Divider(height: 28, indent: 20, endIndent: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'ABOUT',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.volunteer_activism_rounded),
              title: const Text('Credits & licenses'),
              subtitle: const Text('OpenMapTiles and OpenStreetMap'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.of(context).pop();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  onCreditsSelected();
                });
              },
            ),
            const Divider(height: 28, indent: 20, endIndent: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'FILTER',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            if (vectorLayerFilterOptions.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  'Expand a layer, then choose the feature types to show.',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
              ),
              for (final option in vectorLayerFilterOptions)
                _MbTilesLayerFilterCard(
                  option: option,
                  isVisible: visibleVectorLayers.contains(option.id),
                  featureOptions: featureFilterOptions
                      .where((filter) => filter.layerId == option.id)
                      .toList(),
                  enabledFeatureFilterIds: enabledFeatureFilterIds,
                  onLayerVisibilityChanged: (visible) =>
                      onVectorLayerFilterChanged(option.id, visible),
                  onFeatureFilterChanged: onFeatureFilterChanged,
                ),
            ] else
              ListTile(
                leading: const Icon(Icons.filter_list_rounded),
                title: Text(
                  hasMap
                      ? 'No vector layer filters available'
                      : 'Open a vector MBTiles map',
                ),
                subtitle: const Text(
                  'Filters are based on the map’s vector layer metadata',
                ),
              ),
            const Divider(height: 28, indent: 20, endIndent: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'MAP OVERLAYS',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            if (hasGeoPackage) ...[
              ListTile(
                leading: const Icon(Icons.layers_outlined),
                title: const Text('Choose map overlays'),
                subtitle: const Text(
                  'Roads, airports, amenities, land, and more',
                ),
                enabled: isMapReady,
                onTap: isMapReady ? onOpenOverlaySelector : null,
              ),
              ListTile(
                leading: const Icon(Icons.bookmark_add_outlined),
                title: const Text('Save current selection'),
                subtitle: const Text('Create a named overlay preset'),
                enabled: isMapReady,
                onTap: isMapReady ? onSaveOverlayPreset : null,
              ),
              if (overlayPresets.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Text(
                    'SAVED PRESETS',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              for (final preset in overlayPresets)
                ListTile(
                  key: ValueKey('overlay_preset_${preset.name}'),
                  leading: const Icon(Icons.layers),
                  title: Text(preset.name),
                  subtitle: Text(
                    '${preset.filter.selectedLayers.length} layers selected',
                  ),
                  enabled: isMapReady,
                  onTap: isMapReady ? () => onApplyOverlayPreset(preset) : null,
                  trailing: IconButton(
                    tooltip: 'Delete ${preset.name} preset',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => onDeleteOverlayPreset(preset),
                  ),
                ),
            ] else if (!hasMap)
              const ListTile(
                leading: Icon(Icons.layers_outlined),
                title: Text('Open a map to choose overlays'),
              )
            else
              const ListTile(
                leading: Icon(Icons.filter_list_rounded),
                title: Text('Use the Filter section above'),
              ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'Open and explore maps without a connection',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: colors.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MbTilesLayerFilterCard extends StatelessWidget {
  const _MbTilesLayerFilterCard({
    required this.option,
    required this.isVisible,
    required this.featureOptions,
    required this.enabledFeatureFilterIds,
    required this.onLayerVisibilityChanged,
    required this.onFeatureFilterChanged,
  });

  final MbTilesLayerFilterOption option;
  final bool isVisible;
  final List<MbTilesFeatureFilterOption> featureOptions;
  final Set<String> enabledFeatureFilterIds;
  final ValueChanged<bool> onLayerVisibilityChanged;
  final void Function(String filterId, bool enabled) onFeatureFilterChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final filtersByProperty = <String, List<MbTilesFeatureFilterOption>>{};
    for (final filter in featureOptions) {
      final property = filter.property.startsWith('__other__:')
          ? filter.property.substring(10)
          : filter.property;
      (filtersByProperty[property] ??= []).add(filter);
    }

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: PageStorageKey<String>('filter_layer_${option.id}'),
        leading: Icon(Icons.layers_outlined, color: colors.primary),
        title: Text(option.label),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            mbTilesLayerDescription(option.id),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        trailing: Switch(
          key: ValueKey('mbtiles_filter_${option.id}'),
          value: isVisible,
          onChanged: onLayerVisibilityChanged,
        ),
        children: [
          for (final group in filtersByProperty.entries)
            _MbTilesFeatureCategoryGroup(
              layerId: option.id,
              property: group.key,
              options: group.value,
              enabledFeatureFilterIds: enabledFeatureFilterIds,
              onFeatureFilterChanged: onFeatureFilterChanged,
            ),
        ],
      ),
    );
  }
}

class _MbTilesFeatureCategoryGroup extends StatelessWidget {
  const _MbTilesFeatureCategoryGroup({
    required this.layerId,
    required this.property,
    required this.options,
    required this.enabledFeatureFilterIds,
    required this.onFeatureFilterChanged,
  });

  final String layerId;
  final String property;
  final List<MbTilesFeatureFilterOption> options;
  final Set<String> enabledFeatureFilterIds;
  final void Function(String filterId, bool enabled) onFeatureFilterChanged;

  @override
  Widget build(BuildContext context) {
    final selectedCount = options
        .where((option) => enabledFeatureFilterIds.contains(option.id))
        .length;
    return ExpansionTile(
      key: PageStorageKey<String>('filter_group_$layerId:$property'),
      tilePadding: const EdgeInsets.only(left: 56, right: 16),
      childrenPadding: const EdgeInsets.only(left: 28, right: 8, bottom: 8),
      title: Text(mbTilesFeaturePropertyLabel(property)),
      subtitle: Text('$selectedCount of ${options.length} types enabled'),
      children: [
        for (final option in options)
          CheckboxListTile(
            key: ValueKey('mbtiles_feature_filter_${option.id}'),
            value: enabledFeatureFilterIds.contains(option.id),
            onChanged: (enabled) =>
                onFeatureFilterChanged(option.id, enabled ?? false),
            title: Text(option.label),
            subtitle: Text(option.description),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.trailing,
          ),
      ],
    );
  }
}

class CreditsPage extends StatelessWidget {
  const CreditsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Credits & licenses')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Built on open data',
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            'This offline map is made possible by the communities maintaining '
            'open mapping data and map tools.',
            style: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: colors.onSurfaceVariant, height: 1.5),
          ),
          const SizedBox(height: 24),
          _CreditCard(
            icon: Icons.layers_rounded,
            title: 'OpenMapTiles',
            description:
                'Vector map tiles and map schema. © OpenMapTiles contributors.',
            url: 'openmaptiles.org',
            color: colors.primaryContainer,
          ),
          const SizedBox(height: 14),
          _CreditCard(
            icon: Icons.public_rounded,
            title: 'OpenStreetMap',
            description:
                'Map data © OpenStreetMap contributors, available under the '
                'Open Database License (ODbL).',
            url: 'openstreetmap.org/copyright',
            color: colors.secondaryContainer,
          ),
          const SizedBox(height: 20),
          Card(
            color: colors.surfaceContainerHighest,
            child: const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'This app displays locally stored OpenMapTiles data. Map '
                'credits are shown here and on the map screen.',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CreditCard extends StatelessWidget {
  const _CreditCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.url,
    required this.color,
  });

  final IconData icon;
  final String title;
  final String description;
  final String url;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(icon),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                height: 1.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              url,
              style: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(color: Theme.of(context).colorScheme.primary),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyMapState extends StatelessWidget {
  const _EmptyMapState({
    required this.error,
    required this.isLoading,
    required this.onOpenMap,
    this.loadingMessage,
  });

  final String? error;
  final bool isLoading;
  final VoidCallback onOpenMap;
  final String? loadingMessage;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Icon(
                    Icons.map_outlined,
                    size: 52,
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'Your map, offline',
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                'Transfer an .mbtiles or vector .gpkg map to your phone, then '
                'choose it here. The first import copies the map onto your '
                'device; it will open automatically the next time you launch '
                'the app.',
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: colors.onSurfaceVariant, height: 1.5),
                textAlign: TextAlign.center,
              ),
              if (error != null) ...[
                const SizedBox(height: 20),
                Text(
                  error!,
                  style: TextStyle(color: colors.error),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: isLoading ? null : onOpenMap,
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose map file'),
              ),
              if (isLoading && loadingMessage != null) ...[
                const SizedBox(height: 16),
                Text(loadingMessage!),
              ],
              const SizedBox(height: 12),
              Text(
                'Once imported, the map is stored on this device and works '
                'without an internet connection.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: colors.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OfflineMapView extends StatefulWidget {
  const _OfflineMapView({
    required this.controller,
    required this.style,
    required this.archive,
    required this.archiveName,
    required this.position,
    required this.locationStatus,
    required this.savedMarkers,
    required this.onLongPress,
    required this.onSavedMarkerTap,
    required this.isLocating,
    required this.onLocate,
    required this.isDark,
    required this.showDirectionLine,
    required this.directionLineLength,
    required this.directionLineWidth,
    required this.routePoints,
    required this.visibleVectorLayers,
    required this.styleDocument,
    required this.featureFilterOptions,
    required this.enabledFeatureFilterIds,
    required this.onMapReady,
  });

  final MapController controller;
  final vector.Style style;
  final MbTilesVectorTileProvider archive;
  final String archiveName;
  final Position? position;
  final _DeviceLocationStatus? locationStatus;
  final List<_SavedMapMarker> savedMarkers;
  final ValueChanged<LatLng> onLongPress;
  final ValueChanged<_SavedMapMarker> onSavedMarkerTap;
  final bool isLocating;
  final VoidCallback onLocate;
  final bool isDark;
  final bool showDirectionLine;
  final double directionLineLength;
  final double directionLineWidth;
  final List<LatLng> routePoints;
  final Set<String> visibleVectorLayers;
  final Map<String, Object?> styleDocument;
  final List<MbTilesFeatureFilterOption> featureFilterOptions;
  final Set<String> enabledFeatureFilterIds;
  final VoidCallback onMapReady;

  @override
  State<_OfflineMapView> createState() => _OfflineMapViewState();
}

class _OfflineMapViewState extends State<_OfflineMapView> {
  double _cameraZoom = 0;
  double _latitude = 64;
  double _cameraRotation = 0;
  late vector.Theme _activeTheme = _buildActiveTheme();

  MapController get controller => widget.controller;
  vector.Style get style => widget.style;
  MbTilesVectorTileProvider get archive => widget.archive;
  String get archiveName => widget.archiveName;
  Position? get position => widget.position;
  bool get isLocating => widget.isLocating;
  VoidCallback get onLocate => widget.onLocate;
  bool get isDark => widget.isDark;

  @override
  void didUpdateWidget(covariant _OfflineMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style.theme.id != widget.style.theme.id ||
        !identical(oldWidget.styleDocument, widget.styleDocument) ||
        !identical(
          oldWidget.featureFilterOptions,
          widget.featureFilterOptions,
        ) ||
        !setEquals(oldWidget.visibleVectorLayers, widget.visibleVectorLayers) ||
        !setEquals(
          oldWidget.enabledFeatureFilterIds,
          widget.enabledFeatureFilterIds,
        )) {
      _activeTheme = _buildActiveTheme();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bounds = archive.metadata.bounds;
    return Stack(
      children: [
        FlutterMap(
          mapController: controller,
          options: MapOptions(
            initialCenter:
                archive.metadata.center ??
                bounds?.center ??
                const LatLng(64.5, 26),
            initialZoom: archive.metadata.centerZoom ?? 4.5,
            minZoom: 2,
            maxZoom: math.max(20.0, archive.maximumZoom.toDouble()),
            onLongPress: (_, point) => widget.onLongPress(point),
            onMapReady: () {
              _updateCamera(controller.camera);
              widget.onMapReady();
            },
            onPositionChanged: (camera, _) => _updateCamera(camera),
            initialCameraFit: bounds == null
                ? null
                : CameraFit.bounds(
                    bounds: bounds,
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 72),
                    maxZoom: archive.maximumZoom.toDouble(),
                  ),
          ),
          children: [
            vector.VectorTileLayer(
              theme: _activeTheme,
              tileProviders: style.providers,
              rasterSources: style.rasterSources,
              sprites: style.sprites,
              logger: const vector.Logger.console(),
            ),
            if (widget.routePoints.length > 1)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: widget.routePoints,
                    color: Theme.of(context).colorScheme.primary,
                    strokeWidth: 5,
                  ),
                ],
              ),
            if (widget.savedMarkers.isNotEmpty)
              MarkerLayer(
                markers: _savedMapMarkers(
                  markers: widget.savedMarkers,
                  onTap: widget.onSavedMarkerTap,
                  isDark: isDark,
                ),
              ),
            if (position != null)
              CircleLayer(
                circles: [
                  CircleMarker(
                    point: LatLng(position!.latitude, position!.longitude),
                    radius: position!.accuracy,
                    useRadiusInMeter: true,
                    color: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.13),
                    borderColor: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.3),
                    borderStrokeWidth: 1,
                  ),
                ],
              ),
            if (position != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: LatLng(position!.latitude, position!.longitude),
                    width: widget.directionLineLength * 2 + 52,
                    height: widget.directionLineLength * 2 + 52,
                    child: _CurrentLocationArrow(
                      headingDegrees:
                          widget.locationStatus?.headingDegrees ??
                          _positionHeading(position!),
                      showDirectionLine: widget.showDirectionLine,
                      directionLineLength: widget.directionLineLength,
                      directionLineWidth: widget.directionLineWidth,
                    ),
                  ),
                ],
              ),
          ],
        ),
        Positioned(
          left: 16,
          top: 16,
          child: _GpsStatusIndicator(
            position: position,
            status: widget.locationStatus,
            isDark: isDark,
          ),
        ),
        Positioned(
          right: 16,
          top: 16,
          child: _MapNorthIndicator(
            rotationDegrees: _cameraRotation,
            onReset: () => controller.rotate(0),
          ),
        ),
        Positioned(
          left: 12,
          bottom: 62,
          child: MapScaleIndicator(
            zoom: _cameraZoom,
            latitude: _latitude,
            isDark: isDark,
          ),
        ),
        Positioned(
          right: 16,
          bottom: 100,
          child: Column(
            children: [
              FloatingActionButton(
                heroTag: 'locate-me',
                onPressed: isLocating ? null : onLocate,
                tooltip: 'Find my location',
                child: isLocating
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Icon(Icons.my_location_rounded),
              ),
              const SizedBox(height: 12),
              _MapControl(
                icon: Icons.add,
                label: 'Zoom in',
                onPressed: () => _zoom(1),
              ),
              const SizedBox(height: 8),
              _MapControl(
                icon: Icons.remove,
                label: 'Zoom out',
                onPressed: () => _zoom(-1),
              ),
            ],
          ),
        ),
        Positioned(
          left: 12,
          right: 76,
          bottom: 12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface
                  .withValues(alpha: isDark ? 0.92 : 0.96),
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [
                BoxShadow(color: Colors.black12, blurRadius: 8),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.savedMarkers.isEmpty)
                    Text(
                      'Long-press the map to save a named marker',
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  Text(
                    '$archiveName · © OpenStreetMap contributors · OpenMapTiles',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _zoom(double offset) {
    final camera = controller.camera;
    controller.move(camera.center, camera.zoom + offset);
  }

  void _updateCamera(MapCamera camera) {
    if (!mounted ||
        ((_cameraZoom - camera.zoom).abs() < 0.01 &&
            (_latitude - camera.center.latitude).abs() < 0.01 &&
            (_cameraRotation - camera.rotation).abs() < 0.1)) {
      return;
    }
    setState(() {
      _cameraZoom = camera.zoom;
      _latitude = camera.center.latitude;
      _cameraRotation = camera.rotation;
    });
  }

  vector.Theme _buildActiveTheme() => buildFilteredMbTilesTheme(
    styleDocument: widget.styleDocument,
    visibleLayerIds: widget.visibleVectorLayers,
    enabledFeatureFilterIds: widget.enabledFeatureFilterIds,
    featureFilterOptions: widget.featureFilterOptions,
    styleId: style.theme.id,
  );
}

class _GeoPackageMapView extends StatefulWidget {
  const _GeoPackageMapView({
    super.key,
    required this.controller,
    required this.catalog,
    required this.archiveName,
    required this.position,
    required this.locationStatus,
    required this.savedMarkers,
    required this.onLongPress,
    required this.onSavedMarkerTap,
    required this.isLocating,
    required this.onLocate,
    required this.isDark,
    required this.showDirectionLine,
    required this.directionLineLength,
    required this.directionLineWidth,
    required this.routePoints,
    required this.filter,
    required this.onFilterChanged,
    required this.onMapReady,
  });

  final MapController controller;
  final GeoPackageCatalog catalog;
  final String archiveName;
  final Position? position;
  final _DeviceLocationStatus? locationStatus;
  final List<_SavedMapMarker> savedMarkers;
  final ValueChanged<LatLng> onLongPress;
  final ValueChanged<_SavedMapMarker> onSavedMarkerTap;
  final bool isLocating;
  final VoidCallback onLocate;
  final bool isDark;
  final bool showDirectionLine;
  final double directionLineLength;
  final double directionLineWidth;
  final List<LatLng> routePoints;
  final GeoPackageMapFilter filter;
  final ValueChanged<GeoPackageMapFilter> onFilterChanged;
  final VoidCallback onMapReady;

  @override
  State<_GeoPackageMapView> createState() => _GeoPackageMapViewState();
}

class _GeoPackageMapViewState extends State<_GeoPackageMapView> {
  List<GeoPackageFeature> _features = const [];
  String? _error;
  Timer? _loadTimer;
  int _loadRequest = 0;
  double _zoom = 4.5;
  double _latitude = 64;
  double _cameraRotation = 0;

  @override
  void didUpdateWidget(covariant _GeoPackageMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) {
      _scheduleLoad(widget.controller.camera);
    }
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    super.dispose();
  }

  void _scheduleLoad(MapCamera camera) {
    if (_zoom != camera.zoom ||
        _latitude != camera.center.latitude ||
        _cameraRotation != camera.rotation) {
      setState(() {
        _zoom = camera.zoom;
        _latitude = camera.center.latitude;
        _cameraRotation = camera.rotation;
      });
    }
    _loadTimer?.cancel();
    final request = ++_loadRequest;
    _loadTimer = Timer(const Duration(milliseconds: 220), () {
      unawaited(_loadFeatures(camera, request));
    });
  }

  Future<void> _loadFeatures(MapCamera camera, int request) async {
    try {
      final features = await loadGeoPackageFeatures(
        catalog: widget.catalog,
        bounds: camera.visibleBounds,
        zoom: camera.zoom.floor(),
        filter: widget.filter,
      );
      if (!mounted || request != _loadRequest) return;
      setState(() {
        _features = features;
        _error = null;
      });
    } on Exception catch (error) {
      if (!mounted || request != _loadRequest) return;
      setState(() => _error = 'Could not read GeoPackage features: $error');
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_error!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.catalog.bounds?.center ?? const LatLng(64.5, 26);
    final polygons = <Polygon>[];
    final lines = <Polyline>[];
    final markers = <Marker>[];
    for (final feature in _features) {
      final color = _featureColor(feature);
      for (final polygon in feature.polygons) {
        if (polygon.isEmpty || polygon.first.length < 3) continue;
        polygons.add(
          Polygon(
            points: polygon.first,
            holePointsList: polygon.length > 1
                ? polygon.skip(1).toList()
                : null,
            color: color.withValues(alpha: 0.2),
            borderColor: color.withValues(alpha: 0.72),
            borderStrokeWidth: 0.8,
          ),
        );
      }
      for (final line in feature.lines) {
        if (line.length < 2) continue;
        lines.add(Polyline(points: line, color: color, strokeWidth: 1.5));
        if (feature.name.isNotEmpty && _zoom >= 12 && line.length > 3) {
          markers.add(
            Marker(
              point: line[line.length ~/ 2],
              width: 120,
              height: 22,
              child: _FeatureNameLabel(
                name: feature.name,
                isDark: widget.isDark,
              ),
            ),
          );
        }
      }
      for (final point in feature.points) {
        final hasName = feature.name.trim().isNotEmpty;
        markers.add(
          Marker(
            point: point,
            width: hasName ? 144 : 22,
            height: hasName ? 30 : 22,
            child: hasName
                ? _PointFeatureLabel(
                    name: feature.name,
                    color: color,
                    isDark: widget.isDark,
                  )
                : Icon(Icons.circle, size: 9, color: color),
          ),
        );
      }
    }

    return Stack(
      children: [
        FlutterMap(
          mapController: widget.controller,
          options: MapOptions(
            initialCenter: center,
            initialZoom: 4.5,
            minZoom: 2,
            maxZoom: 20,
            onLongPress: (_, point) => widget.onLongPress(point),
            initialCameraFit: widget.catalog.bounds == null
                ? null
                : CameraFit.bounds(
                    bounds: widget.catalog.bounds!,
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 72),
                    maxZoom: 8,
                  ),
            onMapReady: () {
              final camera = widget.controller.camera;
              _scheduleLoad(camera);
              widget.onMapReady();
            },
            onPositionChanged: (camera, _) => _scheduleLoad(camera),
          ),
          children: [
            if (polygons.isNotEmpty) PolygonLayer(polygons: polygons),
            if (lines.isNotEmpty) PolylineLayer(polylines: lines),
            if (widget.routePoints.length > 1)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: widget.routePoints,
                    color: Theme.of(context).colorScheme.primary,
                    strokeWidth: 5,
                  ),
                ],
              ),
            if (markers.isNotEmpty) MarkerLayer(markers: markers),
            if (widget.savedMarkers.isNotEmpty)
              MarkerLayer(
                markers: _savedMapMarkers(
                  markers: widget.savedMarkers,
                  onTap: widget.onSavedMarkerTap,
                  isDark: widget.isDark,
                ),
              ),
            if (widget.position != null)
              CircleLayer(
                circles: [
                  CircleMarker(
                    point: LatLng(
                      widget.position!.latitude,
                      widget.position!.longitude,
                    ),
                    radius: widget.position!.accuracy,
                    useRadiusInMeter: true,
                    color: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.13),
                    borderColor: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.3),
                    borderStrokeWidth: 1,
                  ),
                ],
              ),
            if (widget.position != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: LatLng(
                      widget.position!.latitude,
                      widget.position!.longitude,
                    ),
                    width: widget.directionLineLength * 2 + 52,
                    height: widget.directionLineLength * 2 + 52,
                    child: _CurrentLocationArrow(
                      headingDegrees:
                          widget.locationStatus?.headingDegrees ??
                          _positionHeading(widget.position!),
                      showDirectionLine: widget.showDirectionLine,
                      directionLineLength: widget.directionLineLength,
                      directionLineWidth: widget.directionLineWidth,
                    ),
                  ),
                ],
              ),
          ],
        ),
        Positioned(
          left: 16,
          top: 16,
          child: _GpsStatusIndicator(
            position: widget.position,
            status: widget.locationStatus,
            isDark: widget.isDark,
          ),
        ),
        Positioned(
          top: 16,
          right: 16,
          child: _MapNorthIndicator(
            rotationDegrees: _cameraRotation,
            onReset: () => widget.controller.rotate(0),
          ),
        ),
        Positioned(
          top: 78,
          right: 16,
          child: _GeoPackageFilterButton(
            filter: widget.filter,
            onPressed: () => _openLayerFilter(),
          ),
        ),
        Positioned(
          left: 12,
          bottom: 62,
          child: MapScaleIndicator(
            zoom: _zoom,
            latitude: _latitude,
            isDark: widget.isDark,
          ),
        ),
        Positioned(
          right: 16,
          bottom: 100,
          child: Column(
            children: [
              FloatingActionButton(
                heroTag: 'locate-gpkg',
                onPressed: widget.isLocating ? null : widget.onLocate,
                tooltip: 'Find my location',
                child: widget.isLocating
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Icon(Icons.my_location_rounded),
              ),
              const SizedBox(height: 12),
              _MapControl(
                icon: Icons.add,
                label: 'Zoom in',
                onPressed: () => _zoomBy(1),
              ),
              const SizedBox(height: 8),
              _MapControl(
                icon: Icons.remove,
                label: 'Zoom out',
                onPressed: () => _zoomBy(-1),
              ),
            ],
          ),
        ),
        Positioned(
          left: 12,
          right: 76,
          bottom: 12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface
                  .withValues(alpha: widget.isDark ? 0.92 : 0.96),
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [
                BoxShadow(color: Colors.black12, blurRadius: 8),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.savedMarkers.isEmpty)
                    Text(
                      'Long-press the map to save a named marker',
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  Text(
                    '${widget.archiveName} · © OpenStreetMap contributors',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_error != null)
          Positioned(
            left: 12,
            right: 12,
            top: 76,
            child: Material(
              color: Theme.of(context).colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_error!),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _openLayerFilter() async {
    final filter = await _showGeoPackageLayerFilter(
      context,
      widget.catalog,
      widget.filter,
    );
    if (filter != null && mounted) widget.onFilterChanged(filter);
  }

  void _zoomBy(double offset) {
    final camera = widget.controller.camera;
    widget.controller.move(camera.center, camera.zoom + offset);
  }
}

Future<GeoPackageMapFilter?> _showGeoPackageLayerFilter(
  BuildContext context,
  GeoPackageCatalog catalog,
  GeoPackageMapFilter filter,
) => showModalBottomSheet<GeoPackageMapFilter>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) =>
      _GeoPackageLayerFilterSheet(catalog: catalog, filter: filter),
);

class _FeatureNameLabel extends StatelessWidget {
  const _FeatureNameLabel({required this.name, required this.isDark});

  final String name;
  final bool isDark;

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: isDark ? Colors.white : const Color(0xFF26342C),
        fontSize: 10,
        fontWeight: FontWeight.w600,
        shadows: [
          Shadow(color: isDark ? Colors.black : Colors.white, blurRadius: 3),
        ],
      ),
    ),
  );
}

class _PointFeatureLabel extends StatelessWidget {
  const _PointFeatureLabel({
    required this.name,
    required this.color,
    required this.isDark,
  });

  final String name;
  final Color color;
  final bool isDark;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.place_rounded, size: 19, color: color),
      Flexible(
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isDark ? Colors.white : const Color(0xFF26342C),
            fontSize: 10,
            fontWeight: FontWeight.w600,
            shadows: [
              Shadow(
                color: isDark ? Colors.black : Colors.white,
                blurRadius: 3,
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

Color _featureColor(GeoPackageFeature feature) {
  final layer = feature.layerName.toLowerCase();
  if (layer.contains('water') || layer.contains('waterway')) {
    return const Color(0xFF4589B0);
  }
  if (layer.contains('road')) return const Color(0xFFAB6936);
  if (layer.contains('railway')) return const Color(0xFF78578C);
  if (layer.contains('building')) return const Color(0xFF8D8170);
  if (layer.contains('landuse') || layer.contains('natural')) {
    return const Color(0xFF64845D);
  }
  if (layer.contains('protected')) return const Color(0xFF47855D);
  return const Color(0xFFBA713B);
}

class _GeoPackageFilterButton extends StatelessWidget {
  const _GeoPackageFilterButton({
    required this.filter,
    required this.onPressed,
  });

  final GeoPackageMapFilter filter;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final selected = filter.selectedLayers.length;
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.94),
      borderRadius: BorderRadius.circular(22),
      elevation: 2,
      child: ActionChip(
        key: const Key('gpkg_layer_filter_button'),
        avatar: const Icon(Icons.layers_outlined, size: 18),
        label: Text('Map layers · $selected'),
        onPressed: onPressed,
      ),
    );
  }
}

class _GeoPackageLayerFilterSheet extends StatefulWidget {
  const _GeoPackageLayerFilterSheet({
    required this.catalog,
    required this.filter,
  });

  final GeoPackageCatalog catalog;
  final GeoPackageMapFilter filter;

  @override
  State<_GeoPackageLayerFilterSheet> createState() =>
      _GeoPackageLayerFilterSheetState();
}

class _GeoPackageLayerFilterSheetState
    extends State<_GeoPackageLayerFilterSheet> {
  late final Set<String> _selectedLayers = {...widget.filter.selectedLayers};
  late final Map<String, Set<String>> _selectedClasses = {
    for (final entry in widget.filter.selectedFeatureClasses.entries)
      entry.key: {...entry.value},
  };
  late final Future<Map<String, List<String>>> _options =
      loadGeoPackageFilterOptions(widget.catalog);

  void _toggleLayer(String layer, bool selected) {
    setState(() {
      if (selected) {
        _selectedLayers.add(layer);
      } else {
        _selectedLayers.remove(layer);
      }
    });
  }

  void _toggleClass(String layer, String featureClass, List<String> all) {
    final current = {...?_selectedClasses[layer]}
      ..addAll(_selectedClasses.containsKey(layer) ? const <String>[] : all);
    if (!_selectedClasses.containsKey(layer)) {
      current.remove(featureClass);
    } else if (!current.add(featureClass)) {
      current.remove(featureClass);
    }

    setState(() {
      if (current.length == all.length) {
        _selectedClasses.remove(layer);
      } else {
        _selectedClasses[layer] = current;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final layers = widget.catalog.layers;
    return SafeArea(
      child: SizedBox(
        height: media.size.height * 0.82,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, media.viewInsets.bottom + 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Map layers', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                '${_selectedLayers.length} of ${layers.length} layers selected',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      _selectedLayers
                        ..clear()
                        ..addAll(layers.map((layer) => layer.tableName));
                      _selectedClasses.clear();
                    }),
                    child: const Text('Select all'),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _selectedLayers.clear();
                      _selectedClasses.clear();
                    }),
                    child: const Text('Clear all'),
                  ),
                ],
              ),
              const Divider(height: 1),
              Expanded(
                child: FutureBuilder<Map<String, List<String>>>(
                  future: _options,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Center(
                        child: Text(
                          'Could not load layer categories: ${snapshot.error}',
                          textAlign: TextAlign.center,
                        ),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final options = snapshot.data!;
                    return ListView.builder(
                      itemCount: layers.length,
                      itemBuilder: (context, index) {
                        final layer = layers[index];
                        final classes = options[layer.tableName] ?? const [];
                        final selectedClasses =
                            _selectedClasses[layer.tableName];
                        return ExpansionTile(
                          key: PageStorageKey<String>(layer.tableName),
                          enabled: classes.isNotEmpty,
                          leading: Checkbox(
                            value: _selectedLayers.contains(layer.tableName),
                            onChanged: (value) =>
                                _toggleLayer(layer.tableName, value ?? false),
                          ),
                          title: Text(_displayLayerName(layer.featureClass)),
                          subtitle: Text(
                            '${classes.length} feature categories',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          children: [
                            for (final featureClass in classes)
                              CheckboxListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.only(
                                  left: 52,
                                  right: 16,
                                ),
                                title: Text(_displayLayerName(featureClass)),
                                value:
                                    selectedClasses == null ||
                                    selectedClasses.contains(featureClass),
                                onChanged:
                                    _selectedLayers.contains(layer.tableName)
                                    ? (_) => _toggleClass(
                                        layer.tableName,
                                        featureClass,
                                        classes,
                                      )
                                    : null,
                              ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
              const Divider(height: 1),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  key: const Key('gpkg_layer_filter_apply'),
                  onPressed: () => Navigator.of(context).pop(
                    GeoPackageMapFilter(
                      selectedLayers: _selectedLayers,
                      selectedFeatureClasses: _selectedClasses,
                    ),
                  ),
                  child: const Text('Apply'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _displayLayerName(String value) => value
    .replaceAll('_', ' ')
    .split(RegExp(r'\s+'))
    .where((word) => word.isNotEmpty)
    .map((word) => '${word[0].toUpperCase()}${word.substring(1)}')
    .join(' ');

class _MapControl extends StatelessWidget {
  const _MapControl({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 2,
      borderRadius: BorderRadius.circular(10),
      child: IconButton(onPressed: onPressed, tooltip: label, icon: Icon(icon)),
    );
  }
}

class _MapIndicatorSlider extends StatelessWidget {
  const _MapIndicatorSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.valueLabel,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String valueLabel;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text(valueLabel, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    ),
  );
}

class _ActiveRoute {
  _ActiveRoute({
    required this.route,
    required this.profile,
    required this.instructions,
    required this.mapPoints,
    required this.progressMeters,
  });

  final GeoRoute route;
  final VehicleProfile profile;
  final List<RouteInstruction> instructions;
  final List<LatLng> mapPoints;
  final double progressMeters;

  _ActiveRoute copyWith({double? progressMeters}) => _ActiveRoute(
    route: route,
    profile: profile,
    instructions: instructions,
    mapPoints: mapPoints,
    progressMeters: progressMeters ?? this.progressMeters,
  );

  RouteInstruction? get nextInstruction {
    for (final instruction in instructions) {
      if (instruction.distanceAlongRoute > progressMeters + 8) {
        return instruction;
      }
    }
    return null;
  }
}

class _RouteNavigationBar extends StatelessWidget {
  const _RouteNavigationBar({
    required this.activeRoute,
    required this.speedMetersPerSecond,
    required this.onEndRoute,
  });

  final _ActiveRoute activeRoute;
  final double speedMetersPerSecond;
  final VoidCallback onEndRoute;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final next = activeRoute.nextInstruction;
    final remainingMeters = math.max(
      0.0,
      activeRoute.route.distanceMeters - activeRoute.progressMeters,
    );
    final isArrived = remainingMeters < 25;
    final instructionDistance = next == null
        ? remainingMeters
        : math.max(0.0, next.distanceAlongRoute - activeRoute.progressMeters);
    return Material(
      color: colors.surfaceContainer,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(
                    isArrived
                        ? Icons.flag_rounded
                        : activeRoute.profile == VehicleProfile.bicycle
                        ? Icons.directions_bike_rounded
                        : Icons.directions_car_rounded,
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isArrived
                          ? 'Arrived at destination'
                          : '${next?.text ?? 'Continue to destination'} in '
                                '${_formatRouteDistance(instructionDistance)}',
                      key: const Key('route_next_instruction'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Total ${_formatRouteDistance(activeRoute.route.distanceMeters)}'
                      '  ·  GPS ${_formatSpeed(speedMetersPerSecond)}',
                      key: const Key('route_distance_and_speed'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('end_route_button'),
                tooltip: 'End route',
                onPressed: onEndRoute,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatRouteDistance(double meters) => meters >= 1000
    ? '${(meters / 1000).toStringAsFixed(1)} km'
    : '${meters.round()} m';

String _formatSpeed(double metersPerSecond) {
  final kilometersPerHour = math.max(0.0, metersPerSecond) * 3.6;
  return '${kilometersPerHour.round()} km/h';
}

class _DeviceLocationStatus {
  const _DeviceLocationStatus({
    required this.headingDegrees,
    required this.satellitesUsed,
    required this.satellitesVisible,
    required this.averageCn0DbHz,
    required this.satellitesAvailable,
  });

  final double? headingDegrees;
  final int? satellitesUsed;
  final int? satellitesVisible;
  final double? averageCn0DbHz;
  final bool? satellitesAvailable;
}

class _SavedMapMarker {
  const _SavedMapMarker({
    required this.id,
    required this.name,
    this.description = '',
    required this.latitude,
    required this.longitude,
    required this.mapPath,
  });

  final String id;
  final String name;
  final String description;
  final double latitude;
  final double longitude;
  final String mapPath;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'latitude': latitude,
    'longitude': longitude,
    'mapPath': mapPath,
  };

  static _SavedMapMarker fromJson(Object? value) {
    if (value is! Map ||
        value['id'] is! String ||
        value['name'] is! String ||
        (value['description'] != null && value['description'] is! String) ||
        value['latitude'] is! num ||
        value['longitude'] is! num ||
        value['mapPath'] is! String) {
      throw const FormatException('A saved map marker has invalid fields.');
    }
    final latitude = (value['latitude'] as num).toDouble();
    final longitude = (value['longitude'] as num).toDouble();
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const FormatException(
        'A saved map marker has invalid coordinates.',
      );
    }
    return _SavedMapMarker(
      id: value['id'] as String,
      name: value['name'] as String,
      description: value['description'] as String? ?? '',
      latitude: latitude,
      longitude: longitude,
      mapPath: value['mapPath'] as String,
    );
  }
}

enum _MapPointAction {
  copyLatLon,
  copyMgrs,
  saveMarker,
  routeCar,
  routeBicycle,
}

class _MapPointActionResult {
  const _MapPointActionResult(
    this.action, [
    this.name = '',
    this.description = '',
  ]);

  final _MapPointAction action;
  final String name;
  final String description;
}

String _formatLatLon(LatLng point) =>
    '${point.latitude.toStringAsFixed(6)}, ${point.longitude.toStringAsFixed(6)}';

class _MapPointActionsDialog extends StatefulWidget {
  const _MapPointActionsDialog({required this.coordinates, required this.mgrs});

  @override
  State<_MapPointActionsDialog> createState() => _MapPointActionsDialogState();

  final String coordinates;
  final String mgrs;
}

class _MapPointActionsDialogState extends State<_MapPointActionsDialog> {
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Map location'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Latitude, longitude'),
          SelectableText(widget.coordinates),
          const SizedBox(height: 12),
          const Text('MGRS'),
          SelectableText(widget.mgrs),
          const SizedBox(height: 16),
          const Text('Get directions to this point'),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(
              context,
              rootNavigator: true,
            ).pop(const _MapPointActionResult(_MapPointAction.routeCar)),
            icon: const Icon(Icons.directions_car_outlined),
            label: const Text('Route by car'),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(
              context,
              rootNavigator: true,
            ).pop(const _MapPointActionResult(_MapPointAction.routeBicycle)),
            icon: const Icon(Icons.directions_bike_outlined),
            label: const Text('Route by bicycle'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Optional marker name',
              hintText: 'e.g. Trailhead',
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: _saveMarker,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _descriptionController,
            textCapitalization: TextCapitalization.sentences,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Optional description',
              hintText: 'Add details about this point',
              alignLabelWithHint: true,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton.icon(
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).pop(const _MapPointActionResult(_MapPointAction.copyLatLon)),
        icon: const Icon(Icons.copy_rounded),
        label: const Text('Copy lat/lon'),
      ),
      TextButton.icon(
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).pop(const _MapPointActionResult(_MapPointAction.copyMgrs)),
        icon: const Icon(Icons.copy_rounded),
        label: const Text('Copy MGRS'),
      ),
      FilledButton.icon(
        onPressed: _nameController.text.trim().isEmpty
            ? null
            : () => _saveMarker(_nameController.text),
        icon: const Icon(Icons.bookmark_add_outlined),
        label: const Text('Save marker'),
      ),
      TextButton(
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
        child: const Text('Close'),
      ),
    ],
  );

  void _saveMarker(String name) {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) return;
    Navigator.of(context, rootNavigator: true).pop(
      _MapPointActionResult(
        _MapPointAction.saveMarker,
        trimmedName,
        _descriptionController.text.trim(),
      ),
    );
  }
}

List<Marker> _savedMapMarkers({
  required List<_SavedMapMarker> markers,
  required ValueChanged<_SavedMapMarker> onTap,
  required bool isDark,
}) => [
  for (final marker in markers)
    Marker(
      point: LatLng(marker.latitude, marker.longitude),
      width: 152,
      height: 62,
      alignment: Alignment.bottomCenter,
      child: GestureDetector(
        key: ValueKey('saved_map_marker_${marker.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(marker),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              constraints: const BoxConstraints(maxWidth: 140),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF252A26) : Colors.white,
                borderRadius: BorderRadius.circular(8),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 4),
                ],
              ),
              child: Text(
                marker.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ),
            Icon(
              Icons.location_pin,
              color: isDark ? const Color(0xFFFFC857) : const Color(0xFFB44820),
              size: 30,
            ),
          ],
        ),
      ),
    ),
];

double? _positionHeading(Position position) {
  if (position.speed < 0.5 || !position.heading.isFinite) return null;
  return position.heading;
}

class _CurrentLocationArrow extends StatefulWidget {
  const _CurrentLocationArrow({
    required this.headingDegrees,
    required this.showDirectionLine,
    required this.directionLineLength,
    required this.directionLineWidth,
  });

  final double? headingDegrees;
  final bool showDirectionLine;
  final double directionLineLength;
  final double directionLineWidth;

  @override
  State<_CurrentLocationArrow> createState() => _CurrentLocationArrowState();
}

class _CurrentLocationArrowState extends State<_CurrentLocationArrow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late double _displayHeading = widget.headingDegrees ?? 0;
  late Animation<double> _headingAnimation = AlwaysStoppedAnimation(
    _displayHeading,
  );

  @override
  void didUpdateWidget(covariant _CurrentLocationArrow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextHeading = widget.headingDegrees;
    if (nextHeading == null || oldWidget.headingDegrees == nextHeading) return;
    _controller.removeStatusListener(_updateDisplayedHeading);
    _displayHeading = _headingAnimation.value;
    final delta = ((nextHeading - _displayHeading + 540) % 360) - 180;
    final target = _displayHeading + delta;
    _headingAnimation = Tween<double>(
      begin: _displayHeading,
      end: target,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
    _controller
      ..reset()
      ..forward();
    _controller.addStatusListener(_updateDisplayedHeading);
  }

  void _updateDisplayedHeading(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _displayHeading = _headingAnimation.value % 360;
    _controller.removeStatusListener(_updateDisplayedHeading);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final extent = widget.directionLineLength + 26;
    return AnimatedBuilder(
      animation: _headingAnimation,
      builder: (context, _) => CustomPaint(
        size: Size.square(extent * 2),
        painter: _DirectionLinePainter(
          headingDegrees: _headingAnimation.value,
          lineLength: widget.directionLineLength,
          lineWidth: widget.directionLineWidth,
          showLine: widget.showDirectionLine && widget.headingDegrees != null,
          color: colors.primary.withValues(alpha: 0.84),
        ),
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primary,
              shape: BoxShape.circle,
              border: Border.all(color: colors.surface, width: 3),
              boxShadow: const [
                BoxShadow(color: Colors.black26, blurRadius: 8),
              ],
            ),
            child: SizedBox.square(
              dimension: 30,
              child: Center(
                child: widget.headingDegrees == null
                    ? Icon(Icons.circle, size: 11, color: colors.onPrimary)
                    : Transform.rotate(
                        angle: _headingAnimation.value * math.pi / 180,
                        child: Icon(
                          Icons.navigation_rounded,
                          size: 22,
                          color: colors.onPrimary,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DirectionLinePainter extends CustomPainter {
  const _DirectionLinePainter({
    required this.headingDegrees,
    required this.lineLength,
    required this.lineWidth,
    required this.showLine,
    required this.color,
  });

  final double headingDegrees;
  final double lineLength;
  final double lineWidth;
  final bool showLine;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (!showLine) return;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(headingDegrees * math.pi / 180)
      ..drawLine(
        Offset(0, -18),
        Offset(0, -lineLength - 18),
        Paint()
          ..color = color
          ..strokeWidth = lineWidth
          ..strokeCap = StrokeCap.round,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(covariant _DirectionLinePainter oldDelegate) =>
      oldDelegate.headingDegrees != headingDegrees ||
      oldDelegate.lineLength != lineLength ||
      oldDelegate.lineWidth != lineWidth ||
      oldDelegate.showLine != showLine ||
      oldDelegate.color != color;
}

class _GpsStatusIndicator extends StatelessWidget {
  const _GpsStatusIndicator({
    required this.position,
    required this.status,
    required this.isDark,
  });

  final Position? position;
  final _DeviceLocationStatus? status;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = this.status;
    final accuracy = position?.accuracy;
    final satellites =
        kIsWeb ||
            defaultTargetPlatform != TargetPlatform.android ||
            status?.satellitesAvailable == false
        ? 'Satellite data unavailable'
        : status?.satellitesUsed != null
        ? '${status!.satellitesUsed} of ${status.satellitesVisible ?? '—'} satellites'
        : 'Waiting for satellite fix';
    final signal = _signalQuality(status, accuracy);

    return Semantics(
      label: 'GPS status. $satellites. Signal $signal.',
      child: Container(
        constraints: const BoxConstraints(maxWidth: 220),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: isDark ? 0.94 : 0.97),
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.gps_fixed_rounded, size: 16, color: colors.primary),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    satellites,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              'Signal: $signal${accuracy == null ? '' : ' · ±${accuracy.round()} m'}',
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  String _signalQuality(_DeviceLocationStatus? status, double? accuracy) {
    final cn0 = status?.averageCn0DbHz;
    if (cn0 != null) {
      if (cn0 >= 30) return 'Strong';
      if (cn0 >= 20) return 'Fair';
      return 'Weak';
    }
    if (status?.satellitesAvailable == true && status?.satellitesUsed == 0) {
      return 'Searching';
    }
    if (accuracy == null) return 'Acquiring';
    if (accuracy <= 10) return 'Estimated good';
    if (accuracy <= 30) return 'Estimated fair';
    return 'Estimated weak';
  }
}

class MapScaleIndicator extends StatelessWidget {
  const MapScaleIndicator({
    super.key,
    required this.zoom,
    required this.latitude,
    required this.isDark,
  });

  final double zoom;
  final double latitude;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final metersPerPixel =
        math.cos(latitude * math.pi / 180) *
        2 *
        math.pi *
        6378137 /
        (256 * math.pow(2, zoom));
    final meters = _niceScaleDistance(metersPerPixel * 120);
    final width = meters / metersPerPixel;
    final label = meters >= 1000
        ? '${(meters / 1000).toStringAsFixed(meters >= 10000 ? 0 : 1)} km'
        : '${meters.round()} m';

    return DecoratedBox(
      key: const Key('map_scale_indicator'),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: isDark ? 0.92 : 0.96),
        borderRadius: BorderRadius.circular(10),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 8)],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(9, 5, 9, 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelSmall),
            SizedBox(
              width: width.clamp(48.0, 120.0),
              height: 8,
              child: CustomPaint(
                painter: _ScaleBarPainter(color: colors.onSurface),
              ),
            ),
          ],
        ),
      ),
    );
  }

  double _niceScaleDistance(double targetMeters) {
    if (!targetMeters.isFinite || targetMeters <= 0) return 1;
    final exponent = (math.log(targetMeters) / math.ln10).floor();
    final base = math.pow(10, exponent).toDouble();
    for (final factor in [5.0, 2.0, 1.0]) {
      final candidate = factor * base;
      if (candidate <= targetMeters) return candidate;
    }
    return base / 2;
  }
}

class _MapNorthIndicator extends StatelessWidget {
  const _MapNorthIndicator({
    required this.rotationDegrees,
    required this.onReset,
  });

  final double rotationDegrees;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final normalizedRotation = (rotationDegrees % 360 + 360) % 360;
    final signedRotation = normalizedRotation > 180
        ? normalizedRotation - 360
        : normalizedRotation;
    final isRotated = signedRotation.abs() >= 0.5;
    return Material(
      key: const Key('map_north_indicator'),
      color: colors.surface.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(20),
      elevation: 2,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 10, top: 6, bottom: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Transform.rotate(
                  angle: rotationDegrees * math.pi / 180,
                  child: Icon(
                    Icons.navigation_rounded,
                    size: 20,
                    color: colors.primary,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  'N',
                  style: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),
          if (isRotated)
            IconButton(
              key: const Key('reset_map_rotation_button'),
              tooltip: 'Reset map rotation to north',
              visualDensity: VisualDensity.compact,
              onPressed: onReset,
              icon: const Icon(Icons.explore_off_rounded, size: 19),
            )
          else
            const SizedBox(width: 10),
        ],
      ),
    );
  }
}

class _ScaleBarPainter extends CustomPainter {
  const _ScaleBarPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2;
    final y = size.height - 2;
    canvas.drawLine(Offset(1, y), Offset(size.width - 1, y), paint);
    canvas.drawLine(Offset(1, 0), Offset(1, size.height), paint);
    canvas.drawLine(
      Offset(size.width / 2, y - 2),
      Offset(size.width / 2, size.height),
      paint,
    );
    canvas.drawLine(
      Offset(size.width - 1, 0),
      Offset(size.width - 1, size.height),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _ScaleBarPainter oldDelegate) =>
      oldDelegate.color != color;
}

class OfflineMapSearchPage extends StatefulWidget {
  const OfflineMapSearchPage({super.key, required this.onSearch});

  final Future<List<OfflineSearchResult>> Function(String query) onSearch;

  @override
  State<OfflineMapSearchPage> createState() => _OfflineMapSearchPageState();
}

class _OfflineMapSearchPageState extends State<OfflineMapSearchPage> {
  final _queryController = TextEditingController();
  List<OfflineSearchResult> _results = const [];
  bool _isSearching = false;
  String? _error;
  bool _hasSearched = false;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty || _isSearching) return;

    setState(() {
      _isSearching = true;
      _error = null;
      _hasSearched = true;
      _results = const [];
    });
    try {
      final results = await widget.onSearch(normalizedQuery);
      if (mounted) setState(() => _results = results);
    } on Exception catch (error) {
      if (mounted) setState(() => _error = 'Offline search failed: $error');
    } finally {
      if (mounted) setState(() => _isSearching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Search offline map')),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                key: const Key('offline_map_search_field'),
                controller: _queryController,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onSubmitted: _search,
                decoration: InputDecoration(
                  hintText: 'Place, street, address',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: IconButton(
                    tooltip: 'Search',
                    onPressed: () => _search(_queryController.text),
                    icon: const Icon(Icons.arrow_forward_rounded),
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: Text(
                'Searches use only the imported map. Place names are searched '
                'across Finland. Street and address results use detailed tiles '
                'in the current map view, even when zoomed out.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (_isSearching)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              )
            else if (_results.isEmpty)
              Expanded(
                child: Center(
                  child: Text(
                    _hasSearched
                        ? 'No matching names found in the selected map tiles.'
                        : 'Search for a place, street, or address.',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            else
              Expanded(
                child: ListView.separated(
                  itemCount: _results.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final result = _results[index];
                    return ListTile(
                      leading: const Icon(Icons.place_outlined),
                      title: Text(result.name),
                      subtitle: Text(result.detail),
                      onTap: () => Navigator.of(context).pop(result),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
