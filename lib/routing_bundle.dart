import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:geo_route_finder/geo_route_finder.dart';
import 'package:path/path.dart' as p;

const routingBundleFormatVersion = 1;
const routingBundleGraphId = 'prebuilt-region-v1';
const routingBundleManifestName = 'routing-bundle.json';
const routingBundleProfiles = ['car', 'bicycle'];

class RoutingBundleImportRequest {
  const RoutingBundleImportRequest({
    required this.archivePath,
    required this.stagingDirectoryPath,
  });

  final String archivePath;
  final String stagingDirectoryPath;
}

class RoutingBundleManifest {
  const RoutingBundleManifest({required this.regionName});

  final String regionName;

  Map<String, Object> toJson() => {
    'formatVersion': routingBundleFormatVersion,
    'graphId': routingBundleGraphId,
    'regionName': regionName,
    'profiles': routingBundleProfiles,
  };

  static RoutingBundleManifest parse(Object? value) {
    if (value is! Map ||
        value['formatVersion'] != routingBundleFormatVersion ||
        value['graphId'] != routingBundleGraphId ||
        value['regionName'] is! String ||
        (value['regionName'] as String).trim().isEmpty ||
        value['profiles'] is! List) {
      throw const FormatException('The routing bundle manifest is invalid.');
    }

    final profiles = (value['profiles'] as List).whereType<String>().toSet();
    if (!routingBundleProfiles.every(profiles.contains)) {
      throw const FormatException(
        'The routing bundle must include car and bicycle graphs.',
      );
    }

    return RoutingBundleManifest(
      regionName: (value['regionName'] as String).trim(),
    );
  }
}

String routingBundleGraphFileName(String profile, String extension) =>
    '${routingBundleGraphId}_$profile.$extension';

Future<String> extractRoutingBundle(RoutingBundleImportRequest request) async {
  final input = InputFileStream(request.archivePath);
  Archive? archive;
  try {
    archive = ZipDecoder().decodeStream(input);
    final manifestEntry = archive.find(routingBundleManifestName);
    if (manifestEntry == null || !manifestEntry.isFile) {
      throw const FormatException('The routing bundle has no manifest.');
    }
    if (manifestEntry.size > 64 * 1024) {
      throw const FormatException('Routing bundle manifest is too large.');
    }
    final manifest = RoutingBundleManifest.parse(
      jsonDecode(utf8.decode(manifestEntry.readBytes()!)),
    );

    final compressedSize = await File(request.archivePath).length();
    final maximumExpandedBytes = compressedSize * 2;
    var expandedBytes = 0;
    for (final profile in routingBundleProfiles) {
      final expectedFiles = [
        for (final extension in ['graph', 'index', 'meta'])
          routingBundleGraphFileName(profile, extension),
      ];
      for (final name in expectedFiles) {
        final entry = archive.find(name);
        if (entry == null || !entry.isFile || entry.size <= 0) {
          throw FormatException('Routing bundle is missing $name.');
        }
        expandedBytes += entry.size;
        if (expandedBytes > maximumExpandedBytes) {
          throw const FormatException(
            'Routing bundle expands to an unexpected size. '
            'Regenerate it using the desktop routing tool.',
          );
        }
        if (name.endsWith('.meta') && entry.size > 64 * 1024) {
          throw FormatException(
            'Routing metadata $name is unexpectedly large.',
          );
        }
        final file = File(p.join(request.stagingDirectoryPath, name));
        await file.parent.create(recursive: true);
        final output = OutputFileStream(file.path);
        try {
          entry.writeContent(output);
        } finally {
          output.closeSync();
        }
      }

      final metadataFile = File(
        p.join(
          request.stagingDirectoryPath,
          routingBundleGraphFileName(profile, 'meta'),
        ),
      );
      final metadata = jsonDecode(await metadataFile.readAsString());
      if (metadata is! Map ||
          metadata['formatVersion'] != kGraphFormatVersion ||
          metadata['profileName'] != profile ||
          metadata['nodeCount'] is! int ||
          (metadata['nodeCount'] as int) <= 0 ||
          metadata['edgeCount'] is! int ||
          (metadata['edgeCount'] as int) <= 0) {
        throw FormatException(
          'Routing graph metadata for $profile is invalid or incompatible.',
        );
      }
    }
    return manifest.regionName;
  } finally {
    if (archive != null) await archive.clear();
    await input.close();
  }
}
