import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../models/campus_block.dart';
import '../services/campus_map_service.dart';

enum CampusMapLayer { standard, satellite, threeD }

class _ProjectedPoiLabel {
  final CampusBlock block;
  final Offset offset;

  const _ProjectedPoiLabel(this.block, this.offset);
}

/// Interactive offline-first 3-layer (Default, Satellite, 3D) campus map &
/// pedestrian navigator customized for Sathyabama University (SIST).
class CampusNavigatorView extends StatefulWidget {
  const CampusNavigatorView({super.key});

  @override
  State<CampusNavigatorView> createState() => _CampusNavigatorViewState();
}

class _CampusNavigatorViewState extends State<CampusNavigatorView> {
  static const _srcCampus = 'sist-campus-src';
  static const _srcPois = 'sist-pois-src';
  static const _srcRoute = 'sist-route-src';

  static const _layerBoundaryFill = 'sist-boundary-fill';
  static const _layerBoundaryLine = 'sist-boundary-line';
  static const _layerGreenFill = 'sist-green-fill';
  static const _layerRoadsCasing = 'sist-roads-casing';
  static const _layerRoadsLine = 'sist-roads-line';
  static const _layerBuildings2dFill = 'sist-bldg-2d-fill';
  static const _layerBuildings2dOutline = 'sist-bldg-2d-outline';
  static const _layerBuildings3d = 'sist-bldg-3d-extrusion';
  static const _layerSelected3d = 'sist-bldg-selected-extrusion';
  static const _layerSelected2d = 'sist-bldg-selected-fill';
  static const _layerRouteCasing = 'sist-route-casing';
  static const _layerRouteLine = 'sist-route-line';
  static const _layerPoiCircles = 'sist-poi-circles';

  static const List<String> _categories = [
    'All',
    'Academic',
    'Admin',
    'Research',
    'Hostel',
    'Amenities',
    'Sports',
    'Transport',
  ];

  final CampusMapService _service = CampusMapService();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  MapLibreMapController? _mapController;
  StreamSubscription<Position>? _gpsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _firestoreSub;

  CampusMapLayer _activeLayer = CampusMapLayer.threeD;
  String _selectedCategory = 'All';
  String _searchQuery = '';
  bool _isSearchExpanded = false;

  bool _assetsReady = false;
  bool _styleReady = false;
  bool _isProjectingLabels = false;
  DateTime _lastLabelUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  CampusLatLng? _userGpsLocation;
  double _currentZoom = 16.4;
  CampusBlock? _selectedBlock;
  CampusRouteResult? _activeRoute;
  List<_ProjectedPoiLabel> _projectedLabels = const [];

  @override
  void initState() {
    super.initState();
    _initNavigator();
    _searchFocus.addListener(() {
      if (!mounted) return;
      if (_searchFocus.hasFocus && !_isSearchExpanded) {
        setState(() => _isSearchExpanded = true);
      }
    });
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    _firestoreSub?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _initNavigator() async {
    await _service.loadOfflineAssets();
    if (!mounted) return;
    setState(() => _assetsReady = true);

    if (_styleReady) {
      await _installCampusLayers();
    }

    _startGpsTracking();
    _firestoreSub = _service.listenToFirestoreOverrides(
      onUpdated: () async {
        if (!mounted) return;
        setState(() {});
        await _refreshDynamicSources();
        await _projectVisibleLabels(force: true);
      },
    );
  }

  Future<void> _startGpsTracking() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }

      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && mounted) {
        _handleNewPosition(lastKnown);
      }

      _gpsSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 4,
        ),
      ).listen(
        _handleNewPosition,
        onError: (_) {},
      );
    } catch (_) {
      // Offline / emulator without Play Services still works from campus center.
    }
  }

  void _handleNewPosition(Position pos) {
    if (!mounted) return;
    final nextGps = CampusLatLng(pos.latitude, pos.longitude);
    setState(() {
      _userGpsLocation = nextGps;
      if (_activeRoute != null) {
        _activeRoute = _service.computeWalkingRoute(
          start: nextGps,
          destination: _activeRoute!.destination,
        );
      }
    });
    if (_activeRoute != null) {
      _updateRouteGeoJson();
    }
  }

  /// Distance origin: student's live GPS when available, otherwise campus core.
  CampusLatLng get _effectiveOrigin =>
      _userGpsLocation ?? CampusMapService.campusCenter;

  bool get _isStudentNearCampus {
    final gps = _userGpsLocation;
    if (gps == null) return false;
    return CampusMapService.distanceBetween(
          gps.lat,
          gps.lng,
          CampusMapService.campusCenter.lat,
          CampusMapService.campusCenter.lng,
        ) <=
        1500.0;
  }

  String _styleAssetForLayer(CampusMapLayer layer) {
    return layer == CampusMapLayer.satellite
        ? 'assets/campus/style_satellite.json'
        : 'assets/campus/style_default.json';
  }

  Future<void> _onMapCreated(MapLibreMapController controller) async {
    _mapController = controller;
    controller.onFeatureTapped.add(_onFeatureTapped);
  }

  Future<void> _onStyleLoaded() async {
    _styleReady = true;
    if (!_assetsReady) return;
    await _installCampusLayers();
    await _projectVisibleLabels(force: true);
  }

  Future<void> _installCampusLayers() async {
    final ctrl = _mapController;
    if (ctrl == null || !_assetsReady || !_styleReady) return;

    final campusGeoJson = _service.buildCampusGeoJsonMap();
    final poiGeoJson =
        _service.buildPoiMarkerGeoJsonMap(selectedBlockId: _selectedBlock?.id);
    final routeGeoJson = _buildRouteGeoJsonMap();

    final isSatellite = _activeLayer == CampusMapLayer.satellite;
    final is3D = _activeLayer == CampusMapLayer.threeD;

    try {
      await ctrl.addGeoJsonSource(_srcCampus, campusGeoJson);
      await ctrl.addGeoJsonSource(_srcPois, poiGeoJson);
      await ctrl.addGeoJsonSource(_srcRoute, routeGeoJson);

      // Campus boundary
      await ctrl.addFillLayer(
        _srcCampus,
        _layerBoundaryFill,
        FillLayerProperties(
          fillColor: isSatellite ? '#1E293B' : '#EEF4EE',
          fillOpacity: isSatellite ? 0.14 : 0.85,
        ),
        filter: ['==', ['get', 'kind'], 'campus_boundary'],
        enableInteraction: false,
      );
      await ctrl.addLineLayer(
        _srcCampus,
        _layerBoundaryLine,
        LineLayerProperties(
          lineColor: isSatellite ? '#38BDF8' : '#2E7D32',
          lineWidth: 2.2,
          lineOpacity: 0.85,
        ),
        filter: ['==', ['get', 'kind'], 'campus_boundary'],
        enableInteraction: false,
      );

      // Campus green zones / lawns
      await ctrl.addFillLayer(
        _srcCampus,
        _layerGreenFill,
        FillLayerProperties(
          fillColor: isSatellite ? '#16A34A' : '#CBE6C8',
          fillOpacity: isSatellite ? 0.25 : 0.9,
        ),
        filter: ['==', ['get', 'kind'], 'green'],
        enableInteraction: false,
      );

      // Campus internal roads and pedestrian walkways
      await ctrl.addLineLayer(
        _srcCampus,
        _layerRoadsCasing,
        LineLayerProperties(
          lineColor: isSatellite ? '#0F172A' : '#CBD5E1',
          lineWidth: 6.5,
          lineCap: 'round',
          lineJoin: 'round',
          lineOpacity: isSatellite ? 0.6 : 0.95,
        ),
        filter: ['==', ['get', 'kind'], 'road'],
        enableInteraction: false,
      );
      await ctrl.addLineLayer(
        _srcCampus,
        _layerRoadsLine,
        LineLayerProperties(
          lineColor: isSatellite ? '#F8FAFC' : '#FFFFFF',
          lineWidth: 4.0,
          lineCap: 'round',
          lineJoin: 'round',
          lineOpacity: isSatellite ? 0.85 : 1.0,
        ),
        filter: ['==', ['get', 'kind'], 'road'],
        enableInteraction: false,
      );

      // Buildings: true 3D extrusion in 3D mode, crisp footprints in Default & Satellite
      if (is3D) {
        await ctrl.addFillExtrusionLayer(
          _srcCampus,
          _layerBuildings3d,
          const FillExtrusionLayerProperties(
            fillExtrusionColor: ['get', 'color'],
            fillExtrusionHeight: ['get', 'height'],
            fillExtrusionBase: 0,
            fillExtrusionOpacity: 0.92,
            fillExtrusionVerticalGradient: true,
          ),
          filter: ['==', ['get', 'kind'], 'building'],
          enableInteraction: true,
        );
        await ctrl.addFillExtrusionLayer(
          _srcCampus,
          _layerSelected3d,
          const FillExtrusionLayerProperties(
            fillExtrusionColor: '#F59E0B',
            fillExtrusionHeight: ['+', ['get', 'height'], 2.5],
            fillExtrusionBase: 0,
            fillExtrusionOpacity: 0.98,
            fillExtrusionVerticalGradient: true,
          ),
          filter: [
            'all',
            ['==', ['get', 'kind'], 'building'],
            ['==', ['get', 'id'], _selectedBlock?.id ?? ''],
          ],
          enableInteraction: false,
        );
      } else {
        await ctrl.addFillLayer(
          _srcCampus,
          _layerBuildings2dFill,
          FillLayerProperties(
            fillColor: ['get', 'color'],
            fillOpacity: isSatellite ? 0.55 : 0.86,
          ),
          filter: ['==', ['get', 'kind'], 'building'],
          enableInteraction: true,
        );
        await ctrl.addLineLayer(
          _srcCampus,
          _layerBuildings2dOutline,
          LineLayerProperties(
            lineColor: isSatellite ? '#FFFFFF' : '#1E293B',
            lineWidth: isSatellite ? 1.4 : 1.0,
            lineOpacity: 0.65,
          ),
          filter: ['==', ['get', 'kind'], 'building'],
          enableInteraction: false,
        );
        await ctrl.addFillLayer(
          _srcCampus,
          _layerSelected2d,
          const FillLayerProperties(
            fillColor: '#F59E0B',
            fillOpacity: 0.92,
          ),
          filter: [
            'all',
            ['==', ['get', 'kind'], 'building'],
            ['==', ['get', 'id'], _selectedBlock?.id ?? ''],
          ],
          enableInteraction: false,
        );
      }

      // Offline walking path layers
      await ctrl.addLineLayer(
        _srcRoute,
        _layerRouteCasing,
        const LineLayerProperties(
          lineColor: '#1E3A8A',
          lineWidth: 9.0,
          lineCap: 'round',
          lineJoin: 'round',
          lineOpacity: 0.45,
        ),
        enableInteraction: false,
      );
      await ctrl.addLineLayer(
        _srcRoute,
        _layerRouteLine,
        const LineLayerProperties(
          lineColor: '#0EA5E9',
          lineWidth: 5.0,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        enableInteraction: false,
      );

      // Interactive POI anchor circles (visible for all buildings & custom admin pins)
      await ctrl.addCircleLayer(
        _srcPois,
        _layerPoiCircles,
        const CircleLayerProperties(
          circleRadius: 5.5,
          circleColor: ['get', 'color'],
          circleStrokeWidth: 2.0,
          circleStrokeColor: '#FFFFFF',
          circleOpacity: 0.95,
        ),
        enableInteraction: true,
      );
    } catch (_) {
      // Safe guard if user switches style rapidly before async layer batch ends.
    }
  }

  Future<void> _refreshDynamicSources() async {
    final ctrl = _mapController;
    if (ctrl == null || !_assetsReady || !_styleReady) return;
    try {
      await ctrl.setGeoJsonSource(_srcCampus, _service.buildCampusGeoJsonMap());
      await ctrl.setGeoJsonSource(
        _srcPois,
        _service.buildPoiMarkerGeoJsonMap(selectedBlockId: _selectedBlock?.id),
      );
      await ctrl.setGeoJsonSource(_srcRoute, _buildRouteGeoJsonMap());
    } catch (_) {}
  }

  Future<void> _updateSelectionHighlight() async {
    final ctrl = _mapController;
    if (ctrl == null || !_styleReady) return;
    final selectedFilter = <dynamic>[
      'all',
      ['==', ['get', 'kind'], 'building'],
      ['==', ['get', 'id'], _selectedBlock?.id ?? ''],
    ];

    try {
      if (_activeLayer == CampusMapLayer.threeD) {
        await ctrl.setLayerFilter(_layerSelected3d, selectedFilter);
      } else {
        await ctrl.setLayerFilter(_layerSelected2d, selectedFilter);
      }
      await ctrl.setGeoJsonSource(
        _srcPois,
        _service.buildPoiMarkerGeoJsonMap(selectedBlockId: _selectedBlock?.id),
      );
    } catch (_) {}
  }

  Map<String, dynamic> _buildRouteGeoJsonMap() {
    final route = _activeRoute;
    if (route == null || route.polylinePoints.length < 2) {
      return {'type': 'FeatureCollection', 'features': <dynamic>[]};
    }

    return {
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'properties': {'kind': 'route'},
          'geometry': {
            'type': 'LineString',
            'coordinates': route.polylinePoints
                .map((pt) => [pt.lng, pt.lat])
                .toList(),
          },
        }
      ],
    };
  }

  Future<void> _updateRouteGeoJson() async {
    final ctrl = _mapController;
    if (ctrl == null || !_styleReady) return;
    try {
      await ctrl.setGeoJsonSource(_srcRoute, _buildRouteGeoJsonMap());
    } catch (_) {}
  }

  Future<void> _switchLayer(CampusMapLayer nextLayer) async {
    if (_activeLayer == nextLayer) return;
    final previousStyle = _styleAssetForLayer(_activeLayer);
    final nextStyle = _styleAssetForLayer(nextLayer);

    setState(() {
      _activeLayer = nextLayer;
    });

    final ctrl = _mapController;
    if (ctrl == null) return;

    final targetTilt = switch (nextLayer) {
      CampusMapLayer.standard => 0.0,
      CampusMapLayer.satellite => 18.0,
      CampusMapLayer.threeD => 52.0,
    };
    final targetBearing = nextLayer == CampusMapLayer.threeD ? -18.0 : 0.0;
    final targetCenter =
        ctrl.cameraPosition?.target ??
        LatLng(
          CampusMapService.campusCenter.lat,
          CampusMapService.campusCenter.lng,
        );
    final targetZoom = nextLayer == CampusMapLayer.threeD
        ? math.max(ctrl.cameraPosition?.zoom ?? 16.4, 16.5)
        : (ctrl.cameraPosition?.zoom ?? 16.2);

    if (previousStyle != nextStyle) {
      _styleReady = false;
      await ctrl.setStyle(nextStyle);
    } else {
      _styleReady = false;
      await ctrl.setStyle(nextStyle);
    }

    await ctrl.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: targetCenter,
          zoom: targetZoom,
          tilt: targetTilt,
          bearing: targetBearing,
        ),
      ),
      duration: const Duration(milliseconds: 520),
    );
  }

  void _onFeatureTapped(
    math.Point<double> point,
    LatLng coordinates,
    String id,
    String layerId,
    Annotation? annotation,
  ) {
    CampusBlock? hit;
    if (id.isNotEmpty) {
      for (final block in _service.blocks) {
        if (block.id == id ||
            block.id == 'bldg_$id' ||
            block.id == 'node_$id') {
          hit = block;
          break;
        }
      }
    }
    hit ??= _service.findNearestBlock(
      coordinates.latitude,
      coordinates.longitude,
      maxDistanceMeters: 75.0,
    );
    if (hit != null) {
      _selectBlock(hit);
    }
  }

  void _onMapClick(math.Point<double> point, LatLng coordinates) {
    if (_isSearchExpanded) {
      _searchFocus.unfocus();
      setState(() => _isSearchExpanded = false);
      return;
    }
    final hit = _service.findNearestBlock(
      coordinates.latitude,
      coordinates.longitude,
      maxDistanceMeters: 60.0,
    );
    if (hit != null) {
      _selectBlock(hit);
    } else if (_selectedBlock != null && _activeRoute == null) {
      setState(() => _selectedBlock = null);
      _updateSelectionHighlight();
      _projectVisibleLabels(force: true);
    }
  }

  Future<void> _selectBlock(CampusBlock block, {bool flyTo = true}) async {
    _searchFocus.unfocus();
    setState(() {
      _selectedBlock = block;
      _isSearchExpanded = false;
    });

    await _updateSelectionHighlight();

    if (flyTo && _mapController != null) {
      final ctrl = _mapController!;
      await ctrl.animateCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(
            target: LatLng(block.lat, block.lng),
            zoom: math.max(_currentZoom, 17.5),
            tilt: _activeLayer == CampusMapLayer.threeD
                ? 54.0
                : (_activeLayer == CampusMapLayer.satellite ? 20.0 : 0.0),
            bearing: _activeLayer == CampusMapLayer.threeD ? -18.0 : 0.0,
          ),
        ),
        duration: const Duration(milliseconds: 500),
      );
    }
    await _projectVisibleLabels(force: true);
  }

  Future<void> _startNavigation(CampusBlock block) async {
    final start = _effectiveOrigin;
    final route = _service.computeWalkingRoute(start: start, destination: block);
    setState(() {
      _selectedBlock = block;
      _activeRoute = route;
      _isSearchExpanded = false;
    });

    await _updateSelectionHighlight();
    await _updateRouteGeoJson();
    await _fitRouteBounds(route);
    await _projectVisibleLabels(force: true);
  }

  Future<void> _stopNavigation() async {
    setState(() {
      _activeRoute = null;
    });
    await _updateRouteGeoJson();
    await _projectVisibleLabels(force: true);
  }

  Future<void> _fitRouteBounds(CampusRouteResult route) async {
    final ctrl = _mapController;
    if (ctrl == null || route.polylinePoints.isEmpty) return;

    double minLat = 90.0, maxLat = -90.0, minLng = 180.0, maxLng = -180.0;
    for (final pt in route.polylinePoints) {
      if (pt.lat < minLat) minLat = pt.lat;
      if (pt.lat > maxLat) maxLat = pt.lat;
      if (pt.lng < minLng) minLng = pt.lng;
      if (pt.lng > maxLng) maxLng = pt.lng;
    }

    if ((maxLat - minLat).abs() < 0.0005 && (maxLng - minLng).abs() < 0.0005) {
      await ctrl.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(route.destination.lat, route.destination.lng),
          17.8,
        ),
      );
      return;
    }

    await ctrl.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat - 0.0004, minLng - 0.0004),
          northeast: LatLng(maxLat + 0.0004, maxLng + 0.0004),
        ),
        left: 56,
        right: 56,
        top: 150,
        bottom: 190,
      ),
      duration: const Duration(milliseconds: 550),
    );
  }

  Future<void> _recenterCampusOrUser() async {
    final ctrl = _mapController;
    if (ctrl == null) return;

    final target = _isStudentNearCampus
        ? LatLng(_userGpsLocation!.lat, _userGpsLocation!.lng)
        : LatLng(
            CampusMapService.campusCenter.lat,
            CampusMapService.campusCenter.lng,
          );

    await ctrl.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: target,
          zoom: 16.5,
          tilt: _activeLayer == CampusMapLayer.threeD
              ? 52.0
              : (_activeLayer == CampusMapLayer.satellite ? 18.0 : 0.0),
          bearing: _activeLayer == CampusMapLayer.threeD ? -18.0 : 0.0,
        ),
      ),
      duration: const Duration(milliseconds: 500),
    );
  }

  Future<void> _projectVisibleLabels({bool force = false}) async {
    final ctrl = _mapController;
    if (ctrl == null || !_assetsReady || !_styleReady || _isProjectingLabels) {
      return;
    }
    final now = DateTime.now();
    if (!force && now.difference(_lastLabelUpdate).inMilliseconds < 65) {
      return;
    }
    _lastLabelUpdate = now;
    _isProjectingLabels = true;

    try {
      final zoom = ctrl.cameraPosition?.zoom ?? _currentZoom;
      final candidateBlocks = _pickLabelCandidates(zoom);
      if (candidateBlocks.isEmpty) {
        if (mounted && _projectedLabels.isNotEmpty) {
          setState(() => _projectedLabels = const []);
        }
        return;
      }

      final screenPoints = await ctrl.toScreenLocationBatch(
        candidateBlocks.map((b) => LatLng(b.lat, b.lng)),
      );
      if (!mounted) return;

      final size = MediaQuery.sizeOf(context);
      final minSpacingSq = zoom >= 17.3 ? 3200.0 : 6200.0;
      final placed = <_ProjectedPoiLabel>[];

      for (int i = 0; i < candidateBlocks.length && i < screenPoints.length; i++) {
        final pt = screenPoints[i];
        final x = pt.x.toDouble();
        final y = pt.y.toDouble();
        if (!x.isFinite || !y.isFinite) continue;
        if (x < 24 || x > size.width - 24 || y < 120 || y > size.height - 200) {
          continue;
        }

        final block = candidateBlocks[i];
        final isPriority =
            block.id == _selectedBlock?.id ||
            block.id == _activeRoute?.destination.id ||
            block.isEvent;

        if (!isPriority) {
          bool overlaps = false;
          for (final existing in placed) {
            final dx = existing.offset.dx - x;
            final dy = existing.offset.dy - y;
            if ((dx * dx + dy * dy) < minSpacingSq) {
              overlaps = true;
              break;
            }
          }
          if (overlaps) continue;
        }

        placed.add(_ProjectedPoiLabel(block, Offset(x, y)));
        if (placed.length >= (zoom >= 17.2 ? 22 : 13)) break;
      }

      setState(() {
        _currentZoom = zoom;
        _projectedLabels = placed;
      });
    } catch (_) {
      // Ignore projection calls while native controller resets style.
    } finally {
      _isProjectingLabels = false;
    }
  }

  List<CampusBlock> _pickLabelCandidates(double zoom) {
    final all = _service.blocks;
    final selectedId = _selectedBlock?.id;
    final destId = _activeRoute?.destination.id;

    final priority = <CampusBlock>[];
    final rest = <CampusBlock>[];

    for (final block in all) {
      if (_selectedCategory != 'All' &&
          block.category.toLowerCase() != _selectedCategory.toLowerCase() &&
          block.id != selectedId &&
          block.id != destId) {
        continue;
      }
      if (block.id == selectedId || block.id == destId || block.isEvent) {
        priority.add(block);
      } else if (zoom >= 16.8 ||
          ['LIB', 'ADMIN', 'RP', 'CSE', 'ECE', 'MECH', 'DENTAL', 'LAW', 'GATE-1', 'BUS', 'AUDI', 'CRB-2', 'CRB-4', 'CRB-14', 'HOSTEL']
              .contains(block.shortCode)) {
        rest.add(block);
      }
    }

    return [...priority, ...rest];
  }

  Color _parseHexColor(String hex) {
    final clean = hex.replaceFirst('#', '');
    if (clean.length == 6) {
      return Color(int.parse('FF$clean', radix: 16));
    }
    return const Color(0xFF2563EB);
  }

  @override
  Widget build(BuildContext context) {
    final searchResults = _service.searchBlocks(
      query: _searchQuery,
      category: _selectedCategory,
      userLocation: _effectiveOrigin,
    );

    return ClipRRect(
      borderRadius: BorderRadius.zero,
      child: Stack(
        children: [
          // Offline-first MapLibre 3D Vector / Satellite Map
          MapLibreMap(
            styleString: _styleAssetForLayer(_activeLayer),
            initialCameraPosition: const CameraPosition(
              target: LatLng(12.8735, 80.2199),
              zoom: 16.4,
              tilt: 52.0,
              bearing: -18.0,
            ),
            androidView: const AndroidMapView(
              surface: AndroidMapSurface.textureView,
              composition: AndroidComposition.flutter,
            ),
            minMaxZoomPreference: const MinMaxZoomPreference(14.5, 19.8),
            trackCameraPosition: true,
            myLocationEnabled: true,
            compassEnabled: false,
            tiltGesturesEnabled: true,
            rotateGesturesEnabled: true,
            logoEnabled: false,
            attributionEnabled: false,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraMove: (_) => _projectVisibleLabels(),
            onCameraIdle: () => _projectVisibleLabels(force: true),
            onMapClick: _onMapClick,
          ),

          // Offline projected building labels (no online glyph font dependency)
          ..._projectedLabels.map((item) {
            final block = item.block;
            final isSelected = block.id == _selectedBlock?.id ||
                block.id == _activeRoute?.destination.id;
            final accent = _parseHexColor(block.color);

            return Positioned(
              left: item.offset.dx - 75,
              top: item.offset.dy - 32,
              width: 150,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: GestureDetector(
                  onTap: () => _selectBlock(block),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0xFF1D4ED8)
                          : Colors.white.withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? Colors.white
                            : accent.withValues(alpha: 0.45),
                        width: isSelected ? 1.5 : 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.16),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: isSelected ? Colors.amberAccent : accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            block.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isSelected ? 11.5 : 10.5,
                              fontWeight: FontWeight.w700,
                              color: isSelected
                                  ? Colors.white
                                  : const Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),

          // Top Floating Search + Category Chips + Live Offline Distance List
          Positioned(
            top: 10,
            left: 12,
            right: 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSearchBarCard(searchResults.length),
                const SizedBox(height: 8),
                _buildCategoryFilterStrip(),
                if (_isSearchExpanded) ...[
                  const SizedBox(height: 8),
                  _buildSearchResultsPanel(searchResults),
                ],
              ],
            ),
          ),

          // Right-Side 3-Layer Switcher + Camera Recenter Controls
          Positioned(
            right: 12,
            bottom: _activeRoute != null
                ? 172
                : (_selectedBlock != null ? 214 : 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildLayerSwitcherCard(),
                const SizedBox(height: 10),
                _buildMapActionButton(
                  icon: _isStudentNearCampus
                      ? Icons.my_location_rounded
                      : Icons.center_focus_strong_rounded,
                  tooltip: _isStudentNearCampus
                      ? 'Center on Me'
                      : 'Recenter Sathyabama Campus',
                  onTap: _recenterCampusOrUser,
                ),
              ],
            ),
          ),

          // Active Offline Walking Route HUD OR Selected Block Detail Sheet
          if (_activeRoute != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: _buildActiveNavigationHud(_activeRoute!),
            )
          else if (_selectedBlock != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: _buildBlockDetailCard(_selectedBlock!),
            )
          else
            Positioned(
              left: 12,
              bottom: 16,
              child: _buildOfflineStatusPill(),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchBarCard(int matchCount) {
    return Material(
      elevation: 4,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(16),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            const Icon(
              Icons.search_rounded,
              color: Color(0xFF1D4ED8),
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                focusNode: _searchFocus,
                onChanged: (val) => setState(() {
                  _searchQuery = val;
                  _isSearchExpanded = true;
                }),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                decoration: InputDecoration(
                  hintText: 'Search CSE, Library, CRB 14, Hostel, Mess...',
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: Colors.grey.shade500,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
            if (_searchQuery.isNotEmpty || _isSearchExpanded)
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  _searchQuery.isNotEmpty
                      ? Icons.close_rounded
                      : Icons.keyboard_arrow_up_rounded,
                  color: Colors.grey.shade600,
                ),
                onPressed: () {
                  _searchCtrl.clear();
                  _searchFocus.unfocus();
                  setState(() {
                    _searchQuery = '';
                    _isSearchExpanded = false;
                  });
                },
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.offline_pin_rounded,
                      size: 13,
                      color: Color(0xFF059669),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '$matchCount',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF059669),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryFilterStrip() {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final cat = _categories[index];
          final isSelected = cat == _selectedCategory;
          return GestureDetector(
            onTap: () {
              setState(() => _selectedCategory = cat);
              _projectVisibleLabels(force: true);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF1E3A8A)
                    : Colors.white.withValues(alpha: 0.95),
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.1),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: Center(
                child: Text(
                  cat == 'Hostel' ? 'Hostels' : cat,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: isSelected ? Colors.white : const Color(0xFF334155),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSearchResultsPanel(List<CampusBlock> results) {
    final origin = _effectiveOrigin;
    final visible = results.take(16).toList();

    return Material(
      elevation: 6,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(16),
      color: Colors.white,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 260),
        child: visible.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'No blocks found matching "$_searchQuery".',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                ),
              )
            : ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount: visible.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: Colors.grey.shade100),
                itemBuilder: (context, index) {
                  final block = visible[index];
                  final distMeters = CampusMapService.distanceBetween(
                    origin.lat,
                    origin.lng,
                    block.lat,
                    block.lng,
                  );
                  final walkMins = math.max(1, (distMeters / 75.0).ceil());
                  final badgeColor = _parseHexColor(block.color);

                  return ListTile(
                    dense: true,
                    onTap: () => _selectBlock(block),
                    leading: Container(
                      width: 44,
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: badgeColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        block.shortCode,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: badgeColor,
                        ),
                      ),
                    ),
                    title: Text(
                      block.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                    subtitle: Text(
                      block.departments.isNotEmpty
                          ? block.departments
                          : block.category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    trailing: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          CampusRouteResult.formatDistanceMeters(distMeters),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF1D4ED8),
                          ),
                        ),
                        Text(
                          '$walkMins min walk',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }

  Widget _buildLayerSwitcherCard() {
    return Material(
      elevation: 5,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(16),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildLayerOption(
              layer: CampusMapLayer.standard,
              icon: Icons.map_outlined,
              label: 'Default',
            ),
            const SizedBox(height: 4),
            _buildLayerOption(
              layer: CampusMapLayer.satellite,
              icon: Icons.satellite_alt_rounded,
              label: 'Satellite',
            ),
            const SizedBox(height: 4),
            _buildLayerOption(
              layer: CampusMapLayer.threeD,
              icon: Icons.view_in_ar_rounded,
              label: '3D',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLayerOption({
    required CampusMapLayer layer,
    required IconData icon,
    required String label,
  }) {
    final active = _activeLayer == layer;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _switchLayer(layer),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 58,
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF1D4ED8) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 18,
              color: active ? Colors.white : const Color(0xFF475569),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: active ? Colors.white : const Color(0xFF475569),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMapActionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Material(
      elevation: 4,
      shadowColor: Colors.black26,
      shape: const CircleBorder(),
      color: Colors.white,
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(icon, color: const Color(0xFF1D4ED8), size: 22),
        onPressed: onTap,
      ),
    );
  }

  Widget _buildOfflineStatusPill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.offline_bolt_rounded,
            size: 16,
            color: Color(0xFF059669),
          ),
          const SizedBox(width: 6),
          Text(
            _isStudentNearCampus
                ? 'GPS Active · Offline Campus Ready'
                : 'Sathyabama Campus · Tap any block',
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF0F172A),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBlockDetailCard(CampusBlock block) {
    final origin = _effectiveOrigin;
    final distMeters = CampusMapService.distanceBetween(
      origin.lat,
      origin.lng,
      block.lat,
      block.lng,
    );
    final etaMins = math.max(1, (distMeters / 75.0).ceil());
    final dir = CampusMapService.bearingLabel(
      origin,
      CampusLatLng(block.lat, block.lng),
    );
    final accent = _parseHexColor(block.color);

    return Material(
      elevation: 8,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(20),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${block.shortCode} · ${block.category}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  '${CampusRouteResult.formatDistanceMeters(distMeters)} · $etaMins min ($dir)',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1D4ED8),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () {
                    setState(() => _selectedBlock = null);
                    _updateSelectionHighlight();
                    _projectVisibleLabels(force: true);
                  },
                  child: Icon(
                    Icons.close_rounded,
                    size: 20,
                    color: Colors.grey.shade500,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              block.name,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
            if (block.departments.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                block.departments,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade700,
                ),
              ),
            ],
            if (block.description.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                block.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF1D4ED8),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => _startNavigation(block),
                icon: const Icon(Icons.directions_walk_rounded, size: 20),
                label: Text(
                  'Navigate Offline · ${CampusRouteResult.formatDistanceMeters(distMeters)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveNavigationHud(CampusRouteResult route) {
    return Material(
      elevation: 10,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(20),
      color: const Color(0xFF0F172A),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0EA5E9).withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.directions_walk_rounded,
                    color: Color(0xFF38BDF8),
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        route.destination.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        route.summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF93C5FD),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Color(0xFF334155)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () => _fitRouteBounds(route),
                    icon: const Icon(Icons.route_rounded, size: 17),
                    label: const Text('Fit Path'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFEF4444),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _stopNavigation,
                    icon: const Icon(Icons.stop_circle_outlined, size: 17),
                    label: const Text(
                      'End Walk',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
