import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show setEquals;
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
import 'package:map_takeover/offline_map_search.dart';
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
  static const _overlayPresetsFile = 'map-overlay-presets.json';
  static const _androidMapImportChannel = MethodChannel(
    'map_takeover/android_map_import',
  );

  final _mapController = MapController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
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
  Set<String> _visibleVectorLayers = const {};
  List<MbTilesLayerFilterOption> _vectorLayerFilterOptions = const [];
  List<MbTilesFeatureFilterOption> _featureFilterOptions = const [];
  Set<String> _enabledFeatureFilterIds = const {};
  GeoPackageMapFilter? _geoPackageFilter;
  List<GeoPackageOverlayPreset> _overlayPresets = const [];
  Position? _currentPosition;
  int _styleRequest = 0;

  bool get _isDark => widget.themeMode == ThemeMode.dark;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreSavedMap());
    unawaited(_restoreOverlayPresets());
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

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          timeLimit: Duration(seconds: 30),
        ),
      );
      if (!mounted) return;

      setState(() => _currentPosition = position);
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
      body: SafeArea(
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
                      isLocating: _isLocating,
                      onLocate: _locateMe,
                      isDark: _isDark,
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
                isLocating: _isLocating,
                onLocate: _locateMe,
                isDark: _isDark,
                visibleVectorLayers: _visibleVectorLayers,
                styleDocument: _styleDocument!,
                featureFilterOptions: _featureFilterOptions,
                enabledFeatureFilterIds: _enabledFeatureFilterIds,
                onMapReady: _setMapReady,
              ),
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
    required this.isLocating,
    required this.onLocate,
    required this.isDark,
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
  final bool isLocating;
  final VoidCallback onLocate;
  final bool isDark;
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
                    width: 36,
                    height: 36,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).colorScheme.surface,
                          width: 4,
                        ),
                        boxShadow: const [
                          BoxShadow(color: Colors.black26, blurRadius: 8),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
          ],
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
              child: Text(
                '$archiveName · © OpenStreetMap contributors · OpenMapTiles',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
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
            (_latitude - camera.center.latitude).abs() < 0.01)) {
      return;
    }
    setState(() {
      _cameraZoom = camera.zoom;
      _latitude = camera.center.latitude;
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
    required this.isLocating,
    required this.onLocate,
    required this.isDark,
    required this.filter,
    required this.onFilterChanged,
    required this.onMapReady,
  });

  final MapController controller;
  final GeoPackageCatalog catalog;
  final String archiveName;
  final Position? position;
  final bool isLocating;
  final VoidCallback onLocate;
  final bool isDark;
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
    if (_zoom != camera.zoom || _latitude != camera.center.latitude) {
      setState(() {
        _zoom = camera.zoom;
        _latitude = camera.center.latitude;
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
            if (markers.isNotEmpty) MarkerLayer(markers: markers),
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
                    width: 36,
                    height: 36,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).colorScheme.surface,
                          width: 4,
                        ),
                        boxShadow: const [
                          BoxShadow(color: Colors.black26, blurRadius: 8),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
        Positioned(
          top: 16,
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
              child: Text(
                '${widget.archiveName} · © OpenStreetMap contributors',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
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
