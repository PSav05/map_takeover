import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:geo_route_finder/geo_route_finder.dart';
import 'package:map_takeover/routing_bundle.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> arguments) async {
  if (arguments.length < 2 || arguments.length > 3) {
    stderr.writeln(
      'Usage: dart run tool/build_routing_bundle.dart '
      '<region.osm.pbf> <output.zip> [region-name]',
    );
    exitCode = 64;
    return;
  }

  final pbfPath = p.absolute(arguments[0]);
  final outputPath = p.absolute(arguments[1]);
  final regionName = arguments.length == 3
      ? arguments[2].trim()
      : p.basenameWithoutExtension(p.basenameWithoutExtension(pbfPath));
  final pbfFile = File(pbfPath);
  if (!await pbfFile.exists()) {
    throw FileSystemException('OSM PBF file not found', pbfPath);
  }
  if (p.extension(outputPath).toLowerCase() != '.zip') {
    throw ArgumentError.value(outputPath, 'outputPath', 'Must end in .zip');
  }
  if (regionName.isEmpty) {
    throw ArgumentError.value(regionName, 'regionName', 'Must not be empty');
  }
  if (!await const OsmPbfParser().isOsmPbf(pbfPath)) {
    throw FormatException('Not a valid OpenStreetMap PBF extract: $pbfPath');
  }

  final outputDirectory = Directory(p.dirname(outputPath));
  await outputDirectory.create(recursive: true);
  final stagingDirectory = await Directory.systemTemp.createTemp(
    'map-takeover-routing-',
  );
  try {
    final storage = LocalFileStorage(directory: stagingDirectory.path);
    for (final profile in [VehicleProfile.car, VehicleProfile.bicycle]) {
      stdout.writeln('Building ${profile.name} graph for $regionName…');
      await OsmConverter(profile: profile).convert(
        inputFile: pbfPath,
        storage: storage,
        graphId: routingBundleGraphId,
      );
    }

    await File(p.join(stagingDirectory.path, routingBundleManifestName))
        .writeAsString(
          jsonEncode(RoutingBundleManifest(regionName: regionName).toJson()),
        );
    stdout.writeln('Packaging graphs into $outputPath…');
    await ZipFileEncoder().zipDirectory(
      stagingDirectory,
      filename: outputPath,
      level: ZipFileEncoder.store,
    );
    stdout.writeln('Routing bundle ready: $outputPath');
  } finally {
    await stagingDirectory.delete(recursive: true);
  }
}
