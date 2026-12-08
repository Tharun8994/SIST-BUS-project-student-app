import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/campus_block.dart';

class _GraphEdge {
  final String targetId;
  final double weightMeters;

  const _GraphEdge(this.targetId, this.weightMeters);
}

/// Loads offline Sathyabama campus GeoJSON + walkway routing graph, caches Admin
/// Firestore block updates locally, and runs offline search + A* pathfinding.
class CampusMapService {
  static const String campusGeoJsonAsset =
      'assets/campus/sathyabama_campus.geojson';
  static const String campusPathsAsset =
      'assets/campus/sathyabama_paths.json';
  static const String _cachePrefsKey = 'cached_campus_blocks_v1';

  static const CampusLatLng campusCenter = CampusLatLng(12.8735, 80.2199);

  /// Average campus walking speed (~75 meters/minute).
  static const double _walkingMetersPerMinute = 75.0;

  /// Max distance from a campus walkway node before falling back to direct line.
  static const double _maxWalkwaySnapMeters = 650.0;

  static const CampusLatLng campusSouthWest = CampusLatLng(12.86945, 80.21465);
  static const CampusLatLng campusNorthEast = CampusLatLng(12.87756, 80.22645);

  String _rawCampusGeoJson = '';
  final List<CampusBlock> _baselineBlocks = [];
  final List<CampusBlock> _overrideBlocks = [];
  final Map<String, CampusLatLng> _graphNodes = {};
  final Map<String, List<_GraphEdge>> _graphEdges = {};
  final List<CampusLatLng> _campusBoundary = [];
  final List<List<CampusLatLng>> _greenPolygons = [];
  final List<List<CampusLatLng>> _roadPolylines = [];
  final List<Map<String, dynamic>> _buildingFootprints = [];

  bool _isLoaded = false;

  bool get isLoaded => _isLoaded;
  int get graphNodeCount => _graphNodes.length;
  List<CampusLatLng> get campusBoundary => List.unmodifiable(_campusBoundary);
  List<List<CampusLatLng>> get greenPolygons => List.unmodifiable(_greenPolygons);
  List<List<CampusLatLng>> get roadPolylines => List.unmodifiable(_roadPolylines);
  List<Map<String, dynamic>> get buildingFootprints =>
      List.unmodifiable(_buildingFootprints);

  /// Combined baseline blocks + cached/cloud Admin overrides, sorted by name.
  List<CampusBlock> get blocks {
    final merged = <String, CampusBlock>{};
    for (final block in _baselineBlocks) {
      merged[block.id] = block;
    }
    for (final overrideBlock in _overrideBlocks) {
      final existing = merged[overrideBlock.id];
      if (existing != null) {
        merged[overrideBlock.id] = existing.copyWith(
          name: overrideBlock.name,
          shortCode: overrideBlock.shortCode,
          category: overrideBlock.category,
          lat: overrideBlock.lat,
          lng: overrideBlock.lng,
          height: overrideBlock.height,
          color: overrideBlock.color,
          departments: overrideBlock.departments,
          description: overrideBlock.description,
          source: 'override',
          isEvent: overrideBlock.isEvent,
        );
      } else {
        merged[overrideBlock.id] = overrideBlock;
      }
    }

    final list = merged.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  /// Loads offline GeoJSON, POI & routing assets plus locally cached overrides.
  Future<void> loadOfflineAssets() async {
    final results = await Future.wait([
      rootBundle.loadString(campusGeoJsonAsset),
      rootBundle.loadString(campusPathsAsset),
    ]);
    loadFromJsonStrings(results[0], results[1]);
    await loadCachedOverrides();
  }

  /// Parses bundled campus GeoJSON and routing JSON directly (testable without
  /// Flutter asset bindings).
  void loadFromJsonStrings(String geoJsonStr, String pathsJsonStr) {
    _rawCampusGeoJson = geoJsonStr;
    _baselineBlocks.clear();
    _graphNodes.clear();
    _graphEdges.clear();
    _campusBoundary.clear();
    _greenPolygons.clear();
    _roadPolylines.clear();
    _buildingFootprints.clear();

    if (geoJsonStr.isNotEmpty) {
      final geo = jsonDecode(geoJsonStr) as Map<String, dynamic>;
      final features = geo['features'] as List<dynamic>? ?? const [];
      for (final rawFeature in features) {
        if (rawFeature is! Map<String, dynamic>) continue;
        final props = rawFeature['properties'] as Map<String, dynamic>? ?? const {};
        final geom = rawFeature['geometry'] as Map<String, dynamic>? ?? const {};
        final kind = props['kind']?.toString();
        final type = geom['type']?.toString();
        final coords = geom['coordinates'] as List<dynamic>?;
        if (coords == null) continue;

        if (kind == 'campus_boundary' && type == 'Polygon' && coords.isNotEmpty) {
          _campusBoundary.addAll(_parseRing(coords.first as List<dynamic>));
        } else if (kind == 'green' && type == 'Polygon' && coords.isNotEmpty) {
          final ring = _parseRing(coords.first as List<dynamic>);
          if (ring.length >= 3) _greenPolygons.add(ring);
        } else if (kind == 'road' && type == 'LineString') {
          final line = _parseRing(coords);
          if (line.length >= 2) _roadPolylines.add(line);
        } else if (kind == 'building' && type == 'Polygon' && coords.isNotEmpty) {
          final ring = _parseRing(coords.first as List<dynamic>);
          if (ring.length >= 3) {
            _buildingFootprints.add({
              'id': props['id']?.toString() ?? '',
              'color': props['color']?.toString() ?? '#2563EB',
              'points': ring,
            });
          }
        }
      }
    }

    final parsed = jsonDecode(pathsJsonStr) as Map<String, dynamic>;
    final pois = (parsed['pois'] as List<dynamic>? ?? const []);
    for (final item in pois) {
      if (item is Map<String, dynamic>) {
        final block = CampusBlock.fromJson(item, defaultSource: 'baseline');
        if (block.id.isNotEmpty) {
          _baselineBlocks.add(block);
        }
      }
    }

    final graph = parsed['graph'] as Map<String, dynamic>?;
    if (graph != null) {
      final rawNodes = graph['nodes'] as Map<String, dynamic>? ?? const {};
      rawNodes.forEach((nodeId, coords) {
        if (coords is List && coords.length >= 2) {
          final lat = (coords[0] as num).toDouble();
          final lng = (coords[1] as num).toDouble();
          _graphNodes[nodeId] = CampusLatLng(lat, lng);
        }
      });

      final rawEdges = graph['edges'] as Map<String, dynamic>? ?? const {};
      rawEdges.forEach((nodeId, adj) {
        if (adj is List) {
          final edges = <_GraphEdge>[];
          for (final entry in adj) {
            if (entry is List && entry.length >= 2) {
              edges.add(
                _GraphEdge(
                  entry[0].toString(),
                  (entry[1] as num).toDouble(),
                ),
              );
            }
          }
          _graphEdges[nodeId] = edges;
        }
      });
    }

    _isLoaded = true;
  }

  /// Loads Admin PWA block overrides saved from previous online sessions.
  Future<void> loadCachedOverrides() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedRaw = prefs.getString(_cachePrefsKey);
      if (cachedRaw == null || cachedRaw.isEmpty) return;

      final list = jsonDecode(cachedRaw) as List<dynamic>;
      _applyOverrides(
        list
            .whereType<Map<String, dynamic>>()
            .map((e) => CampusBlock.fromJson(e, defaultSource: 'admin'))
            .toList(),
      );
    } catch (_) {
      // Corrupt cache never breaks offline campus navigation.
    }
  }

  /// Replaces overrides in memory and persists them to SharedPreferences.
  Future<void> saveCachedOverrides(List<CampusBlock> overrides) async {
    _applyOverrides(overrides);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _cachePrefsKey,
        jsonEncode(overrides.map((b) => b.toJson()).toList()),
      );
    } catch (_) {}
  }

  void _applyOverrides(List<CampusBlock> overrides) {
    _overrideBlocks
      ..clear()
      ..addAll(overrides);
  }

  /// Watches `campus_blocks` in Firestore and caches updates locally whenever
  /// online. Failures never reject or clear offline data.
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
      listenToFirestoreOverrides({
    FirebaseFirestore? firestore,
    void Function()? onUpdated,
  }) {
    try {
      final db = firestore ?? FirebaseFirestore.instance;
      return db.collection('campus_blocks').snapshots().listen(
        (snapshot) async {
          final remoteBlocks = snapshot.docs
              .map(
                (doc) => CampusBlock.fromJson(
                  doc.data(),
                  docId: doc.id,
                  defaultSource: 'admin',
                ),
              )
              .toList();
          await saveCachedOverrides(remoteBlocks);
          onUpdated?.call();
        },
        onError: (_) {
          // Offline / rules timeout leaves cached & bundled data untouched.
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// Merges the bundled building GeoJSON with Admin block names, colors, and
  /// heights so 2D/3D extrusions reflect the latest campus metadata offline.
  Map<String, dynamic> buildCampusGeoJsonMap() {
    if (_rawCampusGeoJson.isEmpty) {
      return {'type': 'FeatureCollection', 'features': <dynamic>[]};
    }

    final baseMap = jsonDecode(_rawCampusGeoJson) as Map<String, dynamic>;
    final byId = {for (final b in blocks) b.id: b};
    final features = (baseMap['features'] as List<dynamic>? ?? const [])
        .map((feature) {
      if (feature is! Map<String, dynamic>) return feature;
      final props = Map<String, dynamic>.from(
        feature['properties'] as Map<String, dynamic>? ?? const {},
      );
      if (props['kind'] == 'building') {
        final bId = props['id']?.toString();
        final block = bId != null ? byId[bId] : null;
        if (block != null) {
          props['name'] = block.name;
          props['shortCode'] = block.shortCode;
          props['category'] = block.category;
          props['height'] = block.height;
          props['color'] = block.color;
          props['departments'] = block.departments;
          props['description'] = block.description;
          props['isNamed'] = true;
        }
      }
      return {
        ...feature,
        'properties': props,
      };
    }).toList();

    return {
      ...baseMap,
      'features': features,
    };
  }

  /// GeoJSON Point collection for all POIs (including custom Admin pins added
  /// without a building polygon footprint).
  Map<String, dynamic> buildPoiMarkerGeoJsonMap({String? selectedBlockId}) {
    final features = blocks.map((block) {
      return {
        'type': 'Feature',
        'id': block.id,
        'properties': {
          'id': block.id,
          'name': block.name,
          'shortCode': block.shortCode,
          'category': block.category,
          'color': block.color,
          'isEvent': block.isEvent,
          'isSelected': block.id == selectedBlockId,
        },
        'geometry': {
          'type': 'Point',
          'coordinates': [block.lng, block.lat],
        },
      };
    }).toList();

    return {
      'type': 'FeatureCollection',
      'features': features,
    };
  }

  /// Searches blocks by query + optional category filter, ranked by relevance
  /// and ascending distance from [userLocation] (falls back to campus center).
  List<CampusBlock> searchBlocks({
    String query = '',
    String category = 'All',
    CampusLatLng? userLocation,
  }) {
    final origin = userLocation ?? campusCenter;
    final trimmed = query.trim().toLowerCase();

    final filtered = blocks.where((block) {
      if (category != 'All' &&
          block.category.toLowerCase() != category.toLowerCase()) {
        return false;
      }
      return block.matchesQuery(query);
    }).toList();

    filtered.sort((a, b) {
      if (trimmed.isNotEmpty) {
        final aStarts = a.name.toLowerCase().startsWith(trimmed) ||
            a.shortCode.toLowerCase() == trimmed;
        final bStarts = b.name.toLowerCase().startsWith(trimmed) ||
            b.shortCode.toLowerCase() == trimmed;
        if (aStarts != bStarts) return aStarts ? -1 : 1;
      }
      final distA = distanceBetween(origin.lat, origin.lng, a.lat, a.lng);
      final distB = distanceBetween(origin.lat, origin.lng, b.lat, b.lng);
      return distA.compareTo(distB);
    });

    return filtered;
  }

  static List<CampusLatLng> _parseRing(List<dynamic> coords) {
    final points = <CampusLatLng>[];
    for (final pt in coords) {
      if (pt is List && pt.length >= 2) {
        final lng = (pt[0] as num).toDouble();
        final lat = (pt[1] as num).toDouble();
        points.add(CampusLatLng(lat, lng));
      }
    }
    return points;
  }

  /// Finds nearest block within [maxDistanceMeters] of tapped map coordinates.
  CampusBlock? findNearestBlock(
    double lat,
    double lng, {
    double maxDistanceMeters = 55.0,
  }) {
    CampusBlock? best;
    double bestDist = double.infinity;

    for (final block in blocks) {
      final d = distanceBetween(lat, lng, block.lat, block.lng);
      if (d < bestDist && d <= maxDistanceMeters) {
        bestDist = d;
        best = block;
      }
    }
    return best;
  }

  /// Computes an offline pedestrian walking path from [start] to [destination]
  /// using A* on Sathyabama's campus walkway graph.
  CampusRouteResult computeWalkingRoute({
    required CampusLatLng start,
    required CampusBlock destination,
  }) {
    final destPoint = CampusLatLng(destination.lat, destination.lng);
    final directDist = distanceBetween(
      start.lat,
      start.lng,
      destPoint.lat,
      destPoint.lng,
    );
    final direction = bearingLabel(start, destPoint);

    if (directDist < 12.0 || _graphNodes.isEmpty) {
      return CampusRouteResult(
        destination: destination,
        polylinePoints: [start, destPoint],
        distanceMeters: directDist,
        etaMinutes: math.max(1, (directDist / _walkingMetersPerMinute).ceil()),
        usedWalkwayGraph: false,
        compassDirection: direction,
      );
    }

    final startNodeId = _nearestGraphNode(start);
    final endNodeId = _nearestGraphNode(destPoint);

    if (startNodeId != null && endNodeId != null) {
      final startNode = _graphNodes[startNodeId]!;
      final snapDist = distanceBetween(
        start.lat,
        start.lng,
        startNode.lat,
        startNode.lng,
      );

      if (snapDist <= _maxWalkwaySnapMeters) {
        final nodePath = _runAStar(startNodeId, endNodeId);
        if (nodePath.isNotEmpty) {
          final points = <CampusLatLng>[start];
          for (final id in nodePath) {
            final pt = _graphNodes[id]!;
            if (distanceBetween(
                  points.last.lat,
                  points.last.lng,
                  pt.lat,
                  pt.lng,
                ) >
                3.0) {
              points.add(pt);
            }
          }
          if (distanceBetween(
                points.last.lat,
                points.last.lng,
                destPoint.lat,
                destPoint.lng,
              ) >
              3.0) {
            points.add(destPoint);
          }

          double totalMeters = 0.0;
          for (int i = 0; i < points.length - 1; i++) {
            totalMeters += distanceBetween(
              points[i].lat,
              points[i].lng,
              points[i + 1].lat,
              points[i + 1].lng,
            );
          }

          return CampusRouteResult(
            destination: destination,
            polylinePoints: points,
            distanceMeters: totalMeters,
            etaMinutes:
                math.max(1, (totalMeters / _walkingMetersPerMinute).ceil()),
            usedWalkwayGraph: true,
            compassDirection: direction,
          );
        }
      }
    }

    return CampusRouteResult(
      destination: destination,
      polylinePoints: [start, destPoint],
      distanceMeters: directDist,
      etaMinutes: math.max(1, (directDist / _walkingMetersPerMinute).ceil()),
      usedWalkwayGraph: false,
      compassDirection: direction,
    );
  }

  String? _nearestGraphNode(CampusLatLng point) {
    String? bestId;
    double bestDist = double.infinity;

    _graphNodes.forEach((id, nodePt) {
      final edges = _graphEdges[id];
      if (edges == null || edges.isEmpty) return;
      final d = distanceBetween(point.lat, point.lng, nodePt.lat, nodePt.lng);
      if (d < bestDist) {
        bestDist = d;
        bestId = id;
      }
    });
    return bestId;
  }

  List<String> _runAStar(String startId, String goalId) {
    if (startId == goalId) return [startId];
    final goalPt = _graphNodes[goalId];
    if (goalPt == null) return const [];

    final open = <String>{startId};
    final cameFrom = <String, String>{};
    final gScore = <String, double>{startId: 0.0};
    final fScore = <String, double>{
      startId: distanceBetween(
        _graphNodes[startId]!.lat,
        _graphNodes[startId]!.lng,
        goalPt.lat,
        goalPt.lng,
      ),
    };

    while (open.isNotEmpty) {
      String current = open.first;
      double lowestF = fScore[current] ?? double.infinity;
      for (final candidate in open) {
        final f = fScore[candidate] ?? double.infinity;
        if (f < lowestF) {
          lowestF = f;
          current = candidate;
        }
      }

      if (current == goalId) {
        final totalPath = <String>[current];
        while (cameFrom.containsKey(current)) {
          current = cameFrom[current]!;
          totalPath.add(current);
        }
        return totalPath.reversed.toList();
      }

      open.remove(current);
      final neighbors = _graphEdges[current] ?? const [];
      for (final edge in neighbors) {
        final neighborPt = _graphNodes[edge.targetId];
        if (neighborPt == null) continue;

        final tentativeG = (gScore[current] ?? double.infinity) + edge.weightMeters;
        if (tentativeG < (gScore[edge.targetId] ?? double.infinity)) {
          cameFrom[edge.targetId] = current;
          gScore[edge.targetId] = tentativeG;
          fScore[edge.targetId] = tentativeG +
              distanceBetween(
                neighborPt.lat,
                neighborPt.lng,
                goalPt.lat,
                goalPt.lng,
              );
          open.add(edge.targetId);
        }
      }
    }

    return const [];
  }

  /// Haversine ground distance in meters.
  static double distanceBetween(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadiusM = 6371000.0;
    final dLat = _degToRad(lat2 - lat1);
    final dLng = _degToRad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_degToRad(lat1)) *
            math.cos(_degToRad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusM * c;
  }

  static String bearingLabel(CampusLatLng from, CampusLatLng to) {
    final lat1 = _degToRad(from.lat);
    final lat2 = _degToRad(to.lat);
    final dLng = _degToRad(to.lng - from.lng);

    final y = math.sin(dLng) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    final degrees = (_radToDeg(math.atan2(y, x)) + 360) % 360;

    const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    return dirs[((degrees + 22.5) ~/ 45) % 8];
  }

  static double _degToRad(double deg) => deg * (math.pi / 180.0);
  static double _radToDeg(double rad) => rad * (180.0 / math.pi);
}
