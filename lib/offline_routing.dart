import 'dart:math' as math;

import 'package:geo_route_finder/geo_route_finder.dart';

class RouteInstruction {
  const RouteInstruction({
    required this.distanceAlongRoute,
    required this.text,
  });

  final double distanceAlongRoute;
  final String text;
}

List<RouteInstruction> buildRouteInstructions(List<GeoCoordinate> geometry) {
  if (geometry.length < 3) return const [];
  final cumulative = List<double>.filled(geometry.length, 0);
  for (var i = 1; i < geometry.length; i++) {
    cumulative[i] =
        cumulative[i - 1] + _distanceMeters(geometry[i - 1], geometry[i]);
  }

  final instructions = <RouteInstruction>[];
  var lastTurnDistance = -double.infinity;
  for (var i = 1; i < geometry.length - 1; i++) {
    final distance = cumulative[i];
    if (distance < 25 || cumulative.last - distance < 25) continue;
    final before = _coordinateAtDistance(geometry, cumulative, distance - 20);
    final after = _coordinateAtDistance(geometry, cumulative, distance + 20);
    final incoming = _bearingDegrees(before, geometry[i]);
    final outgoing = _bearingDegrees(geometry[i], after);
    final turn = _signedAngle(outgoing - incoming);
    if (turn.abs() < 38 || distance - lastTurnDistance < 90) continue;

    final direction = turn.abs() >= 135
        ? 'Make a ${turn > 0 ? 'sharp right' : 'sharp left'}'
        : turn > 0
        ? 'Turn right'
        : 'Turn left';
    instructions.add(
      RouteInstruction(distanceAlongRoute: distance, text: direction),
    );
    lastTurnDistance = distance;
  }
  return instructions;
}

double routeProgressMeters(
  List<GeoCoordinate> geometry,
  GeoCoordinate current,
) {
  if (geometry.length < 2) return 0;
  var progress = 0.0;
  var closestProgress = 0.0;
  var closestDistance = double.infinity;
  for (var i = 0; i < geometry.length; i++) {
    if (i > 0) {
      progress += _distanceMeters(geometry[i - 1], geometry[i]);
    }
    final distance = _distanceMeters(geometry[i], current);
    if (distance < closestDistance) {
      closestDistance = distance;
      closestProgress = progress;
    }
  }
  return closestProgress;
}

GeoCoordinate _coordinateAtDistance(
  List<GeoCoordinate> geometry,
  List<double> cumulative,
  double distance,
) {
  final after = _indexAtDistance(cumulative, distance);
  if (after == 0) return geometry.first;
  final before = after - 1;
  final segmentDistance = cumulative[after] - cumulative[before];
  if (segmentDistance <= 0) return geometry[after];
  final fraction = (distance - cumulative[before]) / segmentDistance;
  return GeoCoordinate(
    lat:
        geometry[before].lat +
        (geometry[after].lat - geometry[before].lat) * fraction,
    lon:
        geometry[before].lon +
        (geometry[after].lon - geometry[before].lon) * fraction,
  );
}

int _indexAtDistance(List<double> cumulative, double distance) {
  var low = 0;
  var high = cumulative.length - 1;
  while (low < high) {
    final middle = (low + high) ~/ 2;
    if (cumulative[middle] < distance) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}

double _distanceMeters(GeoCoordinate a, GeoCoordinate b) {
  const radius = 6371000.0;
  final lat1 = a.lat * math.pi / 180;
  final lat2 = b.lat * math.pi / 180;
  final dLat = lat2 - lat1;
  final dLon = (b.lon - a.lon) * math.pi / 180;
  final haversine =
      math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1) * math.cos(lat2) * math.sin(dLon / 2) * math.sin(dLon / 2);
  return radius *
      2 *
      math.atan2(math.sqrt(haversine), math.sqrt(1 - haversine));
}

double _bearingDegrees(GeoCoordinate a, GeoCoordinate b) {
  final lat1 = a.lat * math.pi / 180;
  final lat2 = b.lat * math.pi / 180;
  final dLon = (b.lon - a.lon) * math.pi / 180;
  final y = math.sin(dLon) * math.cos(lat2);
  final x =
      math.cos(lat1) * math.sin(lat2) -
      math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

double _signedAngle(double degrees) {
  final normalized = (degrees + 180) % 360;
  return normalized < 0 ? normalized + 180 : normalized - 180;
}
