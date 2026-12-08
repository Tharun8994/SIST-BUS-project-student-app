import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bus_sistcap/models/campus_block.dart';
import 'package:bus_sistcap/services/campus_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CampusMapService service;

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    final geoJsonStr =
        File('assets/campus/sathyabama_campus.geojson').readAsStringSync();
    final pathsJsonStr =
        File('assets/campus/sathyabama_paths.json').readAsStringSync();
    service = CampusMapService()..loadFromJsonStrings(geoJsonStr, pathsJsonStr);
  });

  test('loads bundled offline Sathyabama campus blocks and walkway graph', () {
    expect(service.isLoaded, isTrue);
    expect(service.blocks.length, greaterThanOrEqualTo(90));
    expect(service.graphNodeCount, greaterThanOrEqualTo(200));

    expect(
      service.searchBlocks(query: 'Campus Walk').any((b) => b.name == 'Campus Walk'),
      isTrue,
    );
    expect(
      service.searchBlocks(query: 'Building 23').any((b) => b.name == 'Building 23'),
      isTrue,
    );

    final mergedGeoJson = service.buildCampusGeoJsonMap();
    final features = mergedGeoJson['features'] as List<dynamic>;
    expect(features, isNotEmpty);
    expect(service.campusBoundary, isNotEmpty);
    expect(service.buildingFootprints.length, greaterThanOrEqualTo(50));
    expect(service.roadPolylines.length, greaterThanOrEqualTo(50));
  });

  test('searches campus blocks by department, code, and block number offline', () {
    final cseMatches = service.searchBlocks(query: 'CSE');
    expect(
      cseMatches.any(
        (b) => b.shortCode == 'CSE' || b.name.toLowerCase().contains('computer'),
      ),
      isTrue,
    );

    final libMatches = service.searchBlocks(query: 'Library');
    expect(
      libMatches.any((b) => b.name.toLowerCase().contains('central library')),
      isTrue,
    );

    final block14Matches = service.searchBlocks(query: 'Block 14');
    expect(
      block14Matches.any((b) => b.shortCode == 'CRB-14'),
      isTrue,
    );
  });

  test('computes offline A* pedestrian route along campus walkways', () {
    final gate = service.blocks.firstWhere(
      (b) => b.id == 'sist_main_gate',
    );
    final library = service.blocks.firstWhere(
      (b) => b.name == 'Central Library',
    );

    final route = service.computeWalkingRoute(
      start: CampusLatLng(gate.lat, gate.lng),
      destination: library,
    );

    expect(route.usedWalkwayGraph, isTrue);
    expect(route.polylinePoints.length, greaterThan(3));
    expect(route.distanceMeters, greaterThan(400.0));
    expect(route.distanceMeters, lessThan(2000.0));
    expect(route.etaMinutes, greaterThanOrEqualTo(5));
  });

  test('merges Admin PWA override metadata onto baseline buildings', () async {
    await service.saveCachedOverrides([
      const CampusBlock(
        id: 'bldg_1067160063',
        name: 'CRB Block 14 (Updated AI Wing)',
        shortCode: 'CRB-14',
        category: 'Academic',
        lat: 12.874291,
        lng: 80.221828,
        departments: 'AI, CSE, Robotics Classrooms',
        source: 'admin',
      ),
    ]);

    final updated = service.blocks.firstWhere((b) => b.id == 'bldg_1067160063');
    expect(updated.name, 'CRB Block 14 (Updated AI Wing)');
    expect(updated.source, 'override');

    final geoJson = service.buildCampusGeoJsonMap();
    final features = geoJson['features'] as List<dynamic>;
    final matchingFeature = features.cast<Map<String, dynamic>>().firstWhere(
          (f) =>
              (f['properties'] as Map<String, dynamic>)['id'] ==
              'bldg_1067160063',
        );
    expect(
      (matchingFeature['properties'] as Map<String, dynamic>)['name'],
      'CRB Block 14 (Updated AI Wing)',
    );
  });
}
