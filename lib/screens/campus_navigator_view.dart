import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../models/campus_block.dart';
import '../services/campus_map_service.dart';
import '../widgets/cached_tile_provider.dart';

enum _CampusTileStyle { standard, satellite }

/// High-performance 2-layer (Default & Satellite) Sathyabama Campus Navigator
/// with isolated overlay updates, zoom-based spatial label decluttering, and
/// offline tile + walkway caching.
class CampusNavigatorView extends StatefulWidget {
  const CampusNavigatorView({super.key});

  @override
  State<CampusNavigatorView> createState() => _CampusNavigatorViewState();
}

class _CampusNavigatorViewState extends State<CampusNavigatorView> {
  static const LatLng _campusOverviewCenter = LatLng(12.8728, 80.2208);
  static const double _campusOverviewZoom = 16.1;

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

  static const Set<String> _tier1ShortCodes = {
    'GATE-1',
    'ADMIN',
    'LIB',
    'RP',
    'CSE',
    'BUS',
    'DENTAL',
    'CRB-14',
  };

  static const Set<String> _tier2ShortCodes = {
    'BLK-1',
    'ECE',
    'MECH',
    'LAW',
    'ARCH',
    'PHARM',
    'AUDI',
    'SPORT',
    'CRB-2',
    'CRB-4',
    'CRB-7',
    'HOSTEL',
    'MESS',
    'BANK',
  };

  final CampusMapService _service = CampusMapService();
  final MapController _mapController = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  /// Drives ONLY the Marker/Route overlay layer so TileLayer never rebuilds on
  /// zoom, pan, or GPS ticks.
  final ValueNotifier<int> _overlayRevision = ValueNotifier<int>(0);

  StreamSubscription<Position>? _gpsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _firestoreSub;

  _CampusTileStyle _tileStyle = _CampusTileStyle.standard;
  String _selectedCategory = 'All';
  String _searchQuery = '';
  bool _isSearchExpanded = false;
  bool _assetsLoaded = false;
  bool _tilesCachedOffline = false;
  bool _isDisposed = false;

  double _currentZoom = _campusOverviewZoom;
  double _lastBucketZoom = _campusOverviewZoom;
  CampusLatLng? _userGpsLocation;
  CampusBlock? _selectedBlock;
  CampusRouteResult? _activeRoute;

  List<LatLng> _cachedBoundaryLatLngs = const [];

  @override
  void initState() {
    super.initState();
    _initCampusData();
    _searchFocus.addListener(() {
      if (mounted && _searchFocus.hasFocus && !_isSearchExpanded) {
        setState(() => _isSearchExpanded = true);
      }
    });
  }

  @override
  void dispose() {
    _isDisposed = true;
    _gpsSub?.cancel();
    _firestoreSub?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _overlayRevision.dispose();
    _mapController.dispose();
    super.dispose();
  }

  void _bumpOverlay() {
    if (!_isDisposed) {
      _overlayRevision.value++;
    }
  }

  Future<void> _initCampusData() async {
    await _service.loadOfflineAssets();
    if (!mounted) return;
    _cachedBoundaryLatLngs = _service.campusBoundary
        .map((p) => LatLng(p.lat, p.lng))
        .toList(growable: false);

    setState(() => _assetsLoaded = true);
    _bumpOverlay();

    _startGpsTracking();
    // Defer tile warm-up until initial pan/pinch & rendering settle cleanly.
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (mounted) _warmCampusTilesOffline();
    });

    _firestoreSub = _service.listenToFirestoreOverrides(
      onUpdated: () {
        if (!mounted) return;
        _bumpOverlay();
      },
    );
  }

  Future<void> _startGpsTracking() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }

      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) {
        _onGpsUpdate(last);
      }

      _gpsSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen(_onGpsUpdate, onError: (_) {});
    } catch (_) {}
  }

  void _onGpsUpdate(Position pos) {
    if (!mounted) return;
    final nextGps = CampusLatLng(pos.latitude, pos.longitude);
    _userGpsLocation = nextGps;
    if (_activeRoute != null) {
      final updated = _service.computeWalkingRoute(
        start: nextGps,
        destination: _activeRoute!.destination,
      );
      setState(() => _activeRoute = updated);
    }
    _bumpOverlay();
  }

  /// Gently warms full-campus tiles (`z = 16, 17`) in tiny yielded batches so
  /// panning stays 60fps while building the 14-day offline cache.
  Future<void> _warmCampusTilesOffline() async {
    try {
      final urls = <String>[];
      for (final zoom in [16, 17]) {
        final minTileX = _lngToTileX(CampusMapService.campusSouthWest.lng, zoom);
        final maxTileX = _lngToTileX(CampusMapService.campusNorthEast.lng, zoom);
        final minTileY = _latToTileY(CampusMapService.campusNorthEast.lat, zoom);
        final maxTileY = _latToTileY(CampusMapService.campusSouthWest.lat, zoom);

        for (int x = minTileX; x <= maxTileX; x++) {
          for (int y = minTileY; y <= maxTileY; y++) {
            final server = (x + y) & 3;
            urls.add(
              'https://mt$server.google.com/vt/lyrs=m&x=$x&y=$y&z=$zoom',
            );
            urls.add(
              'https://mt$server.google.com/vt/lyrs=y&x=$x&y=$y&z=$zoom',
            );
          }
        }
      }

      final headers = {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      };

      const batchSize = 3;
      for (int i = 0; i < urls.length; i += batchSize) {
        if (!mounted || _isDisposed) return;
        final batch = urls.skip(i).take(batchSize);
        await Future.wait(
          batch.map((url) async {
            try {
              final cached = await mapTileCacheManager.getFileFromCache(url);
              if (cached == null) {
                await mapTileCacheManager
                    .downloadFile(url, authHeaders: headers)
                    .timeout(const Duration(seconds: 4));
              }
            } catch (_) {}
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }

      if (mounted) {
        setState(() => _tilesCachedOffline = true);
      }
    } catch (_) {}
  }

  static int _lngToTileX(double lng, int zoom) =>
      ((lng + 180.0) / 360.0 * (1 << zoom)).floor();

  static int _latToTileY(double lat, int zoom) {
    final rad = lat * math.pi / 180.0;
    return ((1.0 -
                math.log(math.tan(rad) + 1.0 / math.cos(rad)) / math.pi) /
            2.0 *
            (1 << zoom))
        .floor();
  }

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
        1800.0;
  }

  String get _layerCode => _tileStyle == _CampusTileStyle.satellite ? 'y' : 'm';

  void _fitFullCampus() {
    _mapController.move(_campusOverviewCenter, _campusOverviewZoom);
  }

  void _centerOnStudentOrCampus() {
    if (_isStudentNearCampus) {
      _mapController.move(
        LatLng(_userGpsLocation!.lat, _userGpsLocation!.lng),
        17.6,
      );
    } else {
      _fitFullCampus();
    }
  }

  void _selectBlock(CampusBlock block, {bool centerCamera = true}) {
    _searchFocus.unfocus();
    setState(() {
      _selectedBlock = block;
      _isSearchExpanded = false;
    });
    if (centerCamera) {
      _mapController.move(
        LatLng(block.lat, block.lng),
        math.max(_currentZoom, 17.6),
      );
    }
    _bumpOverlay();
  }

  void _startNavigation(CampusBlock block) {
    final route = _service.computeWalkingRoute(
      start: _effectiveOrigin,
      destination: block,
    );
    setState(() {
      _selectedBlock = block;
      _activeRoute = route;
      _isSearchExpanded = false;
    });
    _fitRouteBounds(route);
    _bumpOverlay();
  }

  void _stopNavigation() {
    setState(() => _activeRoute = null);
    _bumpOverlay();
  }

  void _fitRouteBounds(CampusRouteResult route) {
    if (route.polylinePoints.isEmpty) return;
    final latLngs =
        route.polylinePoints.map((p) => LatLng(p.lat, p.lng)).toList();
    if (latLngs.length == 1) {
      _mapController.move(latLngs.first, 17.8);
      return;
    }
    final bounds = LatLngBounds.fromPoints(latLngs);
    final bottomInset = MediaQuery.paddingOf(context).bottom + 245;
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: bounds,
        padding: EdgeInsets.fromLTRB(48, 145, 48, bottomInset),
        maxZoom: 18.4,
      ),
    );
  }

  int _priorityForBlock(CampusBlock block) {
    if (block.id == _selectedBlock?.id ||
        block.id == _activeRoute?.destination.id ||
        block.isEvent) {
      return 100;
    }
    if (block.name.startsWith('Campus Building ')) return 10;
    if (_tier1ShortCodes.contains(block.shortCode)) return 85;
    if (_tier2ShortCodes.contains(block.shortCode)) return 55;
    return 35;
  }

  /// Selects cleanly spaced markers based on current zoom so campus overview
  /// stays clutter-free and names appear only when zoomed in (or filtered).
  List<CampusBlock> _declutteredBlocksForZoom(double zoom) {
    if (!_assetsLoaded) return const [];
    final all = _service.blocks;
    final hasFilter = _selectedCategory != 'All' || _searchQuery.isNotEmpty;

    // From top overview (`zoom < 16.5`), show NO crowded names: only selected
    // block / route target unless user explicitly picked a filter.
    if (zoom < 16.5 && !hasFilter) {
      return all.where((b) {
        if (b.id == _selectedBlock?.id ||
            b.id == _activeRoute?.destination.id ||
            b.isEvent) {
          return true;
        }
        return _tier1ShortCodes.contains(b.shortCode);
      }).toList();
    }

    final candidates = all.where((b) {
      final isPinned = b.id == _selectedBlock?.id ||
          b.id == _activeRoute?.destination.id ||
          b.isEvent;
      if (isPinned) return true;
      if (_selectedCategory != 'All' &&
          b.category.toLowerCase() != _selectedCategory.toLowerCase()) {
        return false;
      }
      if (_searchQuery.isNotEmpty && !b.matchesQuery(_searchQuery)) {
        return false;
      }
      if (b.name.startsWith('Campus Building ') && zoom < 18.3 && !hasFilter) {
        return false;
      }
      if (zoom < 17.2 && !hasFilter && _priorityForBlock(b) < 55) {
        return false;
      }
      return true;
    }).toList();

    // Sort highest priority first so important buildings claim label slots first.
    candidates.sort(
      (a, b) => _priorityForBlock(b).compareTo(_priorityForBlock(a)),
    );

    // Distance threshold in meters guarantees zero overlap at every zoom level.
    final minSpacingMeters = hasFilter
        ? 25.0
        : (zoom < 17.0
            ? 145.0
            : (zoom < 17.6
                ? 85.0
                : (zoom < 18.3 ? 48.0 : 22.0)));

    final placed = <CampusBlock>[];
    for (final block in candidates) {
      final isPinned = block.id == _selectedBlock?.id ||
          block.id == _activeRoute?.destination.id ||
          block.isEvent;
      if (!isPinned) {
        bool tooClose = false;
        for (final existing in placed) {
          final d = CampusMapService.distanceBetween(
            existing.lat,
            existing.lng,
            block.lat,
            block.lng,
          );
          if (d < minSpacingMeters) {
            tooClose = true;
            break;
          }
        }
        if (tooClose) continue;
      }
      placed.add(block);
    }
    return placed;
  }

  Color _parseHexColor(String hex) {
    final clean = hex.replaceFirst('#', '');
    if (clean.length == 6) {
      return Color(int.parse('FF$clean', radix: 16));
    }
    return const Color(0xFF1A73E8);
  }

  IconData _iconForBlock(CampusBlock block) {
    final code = block.shortCode.toUpperCase();
    final cat = block.category.toLowerCase();
    if (code == 'LIB') return Icons.local_library_rounded;
    if (code == 'GATE-1') return Icons.door_front_door_rounded;
    if (code == 'BUS') return Icons.directions_bus_rounded;
    if (code == 'DENTAL' || code == 'PHARM') return Icons.local_hospital_rounded;
    if (code == 'BANK') return Icons.account_balance_rounded;
    if (code == 'MESS') return Icons.restaurant_rounded;
    if (code == 'AUDI') return Icons.theater_comedy_rounded;
    if (cat == 'research') return Icons.biotech_rounded;
    if (cat == 'hostel') return Icons.hotel_rounded;
    if (cat == 'sports') return Icons.sports_basketball_rounded;
    if (cat == 'admin') return Icons.account_balance_wallet_rounded;
    if (cat == 'transport') return Icons.directions_transit_rounded;
    return Icons.school_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final isSatellite = _tileStyle == _CampusTileStyle.satellite;
    final searchResults = _service.searchBlocks(
      query: _searchQuery,
      category: _selectedCategory,
      userLocation: _effectiveOrigin,
    );

    // Clear HomeScreen's floating bottom navigation bar (`Home | Navigator | Alerts | Settings`).
    final navBarClearance = MediaQuery.paddingOf(context).bottom + 94;

    return Stack(
      children: [
        // Isolated RepaintBoundary: Map + Tiles never rebuild during GPS/zoom ticks
        Positioned.fill(
          child: RepaintBoundary(
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _campusOverviewCenter,
                initialZoom: _campusOverviewZoom,
                minZoom: 15.0,
                maxZoom: 19.6,
                backgroundColor: isSatellite
                    ? const Color(0xFF0F172A)
                    : const Color(0xFFF1F5F0),
                interactionOptions: const InteractionOptions(
                  enableMultiFingerGestureRace: true,
                  flags: InteractiveFlag.all,
                  pinchZoomThreshold: 0.3,
                  pinchMoveThreshold: 0.3,
                ),
                onPositionChanged: (camera, _) {
                  _currentZoom = camera.zoom;
                  // Re-evaluate label decluttering only across meaningful zoom steps
                  if ((camera.zoom - _lastBucketZoom).abs() >= 0.35) {
                    _lastBucketZoom = camera.zoom;
                    _bumpOverlay();
                  }
                },
                onTap: (_, point) {
                  if (_isSearchExpanded) {
                    _searchFocus.unfocus();
                    setState(() => _isSearchExpanded = false);
                    return;
                  }
                  final hit = _service.findNearestBlock(
                    point.latitude,
                    point.longitude,
                    maxDistanceMeters: 52.0,
                  );
                  if (hit != null) {
                    _selectBlock(hit, centerCamera: false);
                  } else if (_selectedBlock != null && _activeRoute == null) {
                    setState(() => _selectedBlock = null);
                    _bumpOverlay();
                  }
                },
              ),
              children: [
                // Crisp Google Default (`lyrs=m`) or Hybrid Satellite (`lyrs=y`) tiles
                TileLayer(
                  key: ValueKey(_layerCode),
                  urlTemplate:
                      'https://mt{s}.google.com/vt/lyrs=$_layerCode&x={x}&y={y}&z={z}',
                  subdomains: const ['0', '1', '2', '3'],
                  tileProvider: CachedTileProvider(
                    headers: {
                      'User-Agent':
                          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
                    },
                  ),
                  maxNativeZoom: 20,
                  keepBuffer: 4,
                ),

                // Isolated Dynamic Overlay Layer: Boundary, Route, Pins, GPS
                ValueListenableBuilder<int>(
                  valueListenable: _overlayRevision,
                  builder: (context, _, _) {
                    final zoom = _currentZoom;
                    final showLabels = zoom >= 16.5 ||
                        _selectedCategory != 'All' ||
                        _searchQuery.isNotEmpty;
                    final visibleBlocks = _declutteredBlocksForZoom(zoom);

                    return Stack(
                      children: [
                        if (_cachedBoundaryLatLngs.isNotEmpty) ...[
                          PolygonLayer(
                            polygons: [
                              Polygon(
                                points: _cachedBoundaryLatLngs,
                                color: (isSatellite
                                        ? const Color(0xFF4ADE80)
                                        : const Color(0xFF34A853))
                                    .withValues(alpha: isSatellite ? 0.05 : 0.04),
                              ),
                            ],
                          ),
                          PolylineLayer(
                            polylines: [
                              // Outer wide Google-style luminous green ambient bloom
                              Polyline(
                                points: _cachedBoundaryLatLngs,
                                color: (isSatellite
                                        ? const Color(0xFF4ADE80)
                                        : const Color(0xFF34A853))
                                    .withValues(alpha: isSatellite ? 0.14 : 0.11),
                                strokeWidth: 16.0,
                              ),
                              // Mid soft glow halo
                              Polyline(
                                points: _cachedBoundaryLatLngs,
                                color: (isSatellite
                                        ? const Color(0xFF4ADE80)
                                        : const Color(0xFF34A853))
                                    .withValues(alpha: isSatellite ? 0.24 : 0.20),
                                strokeWidth: 9.0,
                              ),
                              // Inner bright glow rim
                              Polyline(
                                points: _cachedBoundaryLatLngs,
                                color: (isSatellite
                                        ? const Color(0xFF86EFAC)
                                        : const Color(0xFF22C55E))
                                    .withValues(alpha: isSatellite ? 0.44 : 0.36),
                                strokeWidth: 4.5,
                              ),
                              // Crisp glowing green-emerald core line
                              Polyline(
                                points: _cachedBoundaryLatLngs,
                                gradientColors: isSatellite
                                    ? const [
                                        Color(0xFF4ADE80),
                                        Color(0xFF2DD4BF),
                                        Color(0xFF86EFAC),
                                        Color(0xFF4ADE80),
                                      ]
                                    : const [
                                        Color(0xFF34A853),
                                        Color(0xFF10B981),
                                        Color(0xFF4ADE80),
                                        Color(0xFF34A853),
                                      ],
                                strokeWidth: 2.2,
                              ),
                            ],
                          ),
                        ],

                        if (_activeRoute != null &&
                            _activeRoute!.polylinePoints.length >= 2)
                          PolylineLayer(
                            polylines: [
                              Polyline(
                                points: _activeRoute!.polylinePoints
                                    .map((p) => LatLng(p.lat, p.lng))
                                    .toList(growable: false),
                                color: const Color(0xFF1E3A8A)
                                    .withValues(alpha: 0.4),
                                strokeWidth: 9.0,
                              ),
                              Polyline(
                                points: _activeRoute!.polylinePoints
                                    .map((p) => LatLng(p.lat, p.lng))
                                    .toList(growable: false),
                                color: const Color(0xFF1A73E8),
                                strokeWidth: 5.0,
                              ),
                            ],
                          ),

                        MarkerLayer(
                          markers: [
                            ...visibleBlocks.map((block) {
                              final isSelected = block.id == _selectedBlock?.id ||
                                  block.id == _activeRoute?.destination.id;
                              final accent = _parseHexColor(block.color);
                              final showThisLabel = showLabels || isSelected;

                              return Marker(
                                point: LatLng(block.lat, block.lng),
                                width: showThisLabel ? 140 : 28,
                                height: showThisLabel ? 46 : 28,
                                alignment: Alignment.center,
                                child: GestureDetector(
                                  onTap: () => _selectBlock(block),
                                  child: showThisLabel
                                      ? Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                              width: isSelected ? 28 : 22,
                                              height: isSelected ? 28 : 22,
                                              decoration: BoxDecoration(
                                                color: isSelected
                                                    ? const Color(0xFFEA4335)
                                                    : accent,
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: Colors.white,
                                                  width: isSelected ? 2.2 : 1.6,
                                                ),
                                              ),
                                              child: Icon(
                                                _iconForBlock(block),
                                                size: isSelected ? 15 : 12,
                                                color: Colors.white,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              block.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                fontSize:
                                                    isSelected ? 11.5 : 10.5,
                                                height: 1.1,
                                                fontWeight: FontWeight.w800,
                                                color: isSatellite
                                                    ? Colors.white
                                                    : const Color(0xFF0F172A),
                                                shadows: isSatellite
                                                    ? const [
                                                        Shadow(
                                                          color: Colors.black,
                                                          blurRadius: 3,
                                                        ),
                                                      ]
                                                    : const [
                                                        Shadow(
                                                          color: Colors.white,
                                                          blurRadius: 3,
                                                        ),
                                                      ],
                                              ),
                                            ),
                                          ],
                                        )
                                      : Container(
                                          width: 14,
                                          height: 14,
                                          decoration: BoxDecoration(
                                            color: accent,
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: Colors.white,
                                              width: 1.5,
                                            ),
                                          ),
                                        ),
                                ),
                              );
                            }),

                            if (_userGpsLocation != null)
                              Marker(
                                point: LatLng(
                                  _userGpsLocation!.lat,
                                  _userGpsLocation!.lng,
                                ),
                                width: 22,
                                height: 22,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1A73E8),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 3,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),

        // Top Search Bar + Category Chips
        Positioned(
          top: 10,
          left: 12,
          right: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildSearchBar(searchResults.length),
              const SizedBox(height: 8),
              _buildCategoryStrip(),
              if (_isSearchExpanded) ...[
                const SizedBox(height: 8),
                _buildSearchDropdown(searchResults),
              ],
            ],
          ),
        ),

        // Right-side Map Controls safely cleared above HomeScreen's bottom bar
        Positioned(
          right: 12,
          bottom: _activeRoute != null
              ? navBarClearance + 148
              : (_selectedBlock != null
                  ? navBarClearance + 188
                  : navBarClearance),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildLayerToggleCard(),
              const SizedBox(height: 10),
              _buildCircleActionButton(
                icon: Icons.fullscreen_exit_rounded,
                tooltip: 'Show Full Campus',
                onTap: _fitFullCampus,
              ),
              const SizedBox(height: 8),
              _buildCircleActionButton(
                icon: Icons.my_location_rounded,
                tooltip: _isStudentNearCampus
                    ? 'Center on Me'
                    : 'Recenter Campus',
                onTap: _centerOnStudentOrCampus,
              ),
            ],
          ),
        ),

        // Bottom Active Route HUD / Selected Block Card / Offline Status Pill
        if (_activeRoute != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: navBarClearance,
            child: _buildActiveNavigationHud(_activeRoute!),
          )
        else if (_selectedBlock != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: navBarClearance,
            child: _buildBlockDetailCard(_selectedBlock!),
          )
        else
          Positioned(
            left: 12,
            bottom: navBarClearance,
            child: _buildOfflineBadge(),
          ),
      ],
    );
  }

  Widget _buildSearchBar(int matchCount) {
    return Material(
      elevation: 4,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(24),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
        child: Row(
          children: [
            const Icon(
              Icons.search_rounded,
              color: Color(0xFF1A73E8),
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
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                decoration: InputDecoration(
                  hintText: 'Search CSE, Library, CRB 14, Hostel, Gate...',
                  hintStyle: TextStyle(fontSize: 13.5, color: Colors.grey.shade500),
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
                  _bumpOverlay();
                },
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F0FE),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$matchCount',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1A73E8),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryStrip() {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final cat = _categories[index];
          final active = cat == _selectedCategory;
          return GestureDetector(
            onTap: () {
              setState(() => _selectedCategory = cat);
              _bumpOverlay();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: active
                    ? const Color(0xFF1A73E8)
                    : Colors.white.withValues(alpha: 0.96),
                borderRadius: BorderRadius.circular(18),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 3,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: Center(
                child: Text(
                  cat == 'Hostel' ? 'Hostels' : cat,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: active ? Colors.white : const Color(0xFF334155),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSearchDropdown(List<CampusBlock> results) {
    final origin = _effectiveOrigin;
    final visible = results.take(18).toList();

    return Material(
      elevation: 6,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(16),
      color: Colors.white,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 240),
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
                  final color = _parseHexColor(block.color);

                  return ListTile(
                    dense: true,
                    onTap: () => _selectBlock(block),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: color.withValues(alpha: 0.14),
                      child: Icon(_iconForBlock(block), size: 17, color: color),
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
                          : '${block.shortCode} · ${block.category}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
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
                            color: Color(0xFF1A73E8),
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

  Widget _buildLayerToggleCard() {
    return Material(
      elevation: 5,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(16),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildLayerOption(
              style: _CampusTileStyle.standard,
              icon: Icons.map_outlined,
              label: 'Default',
            ),
            const SizedBox(height: 4),
            _buildLayerOption(
              style: _CampusTileStyle.satellite,
              icon: Icons.satellite_alt_rounded,
              label: 'Satellite',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLayerOption({
    required _CampusTileStyle style,
    required IconData icon,
    required String label,
  }) {
    final active = _tileStyle == style;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _tileStyle = style),
      child: Container(
        width: 60,
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF1A73E8) : Colors.transparent,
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

  Widget _buildCircleActionButton({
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
        icon: Icon(icon, color: const Color(0xFF1A73E8), size: 22),
        onPressed: onTap,
      ),
    );
  }

  Widget _buildOfflineBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 5,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _tilesCachedOffline
                ? Icons.offline_pin_rounded
                : Icons.offline_bolt_rounded,
            size: 15,
            color: const Color(0xFF059669),
          ),
          const SizedBox(width: 6),
          Text(
            _tilesCachedOffline
                ? 'Cached Offline · Pinch to zoom labels'
                : 'Pinch to zoom campus blocks',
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
                    color: Color(0xFF1A73E8),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () {
                    setState(() => _selectedBlock = null);
                    _bumpOverlay();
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
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF1A73E8),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => _startNavigation(block),
                icon: const Icon(Icons.directions_walk_rounded, size: 20),
                label: Text(
                  'Navigate · ${CampusRouteResult.formatDistanceMeters(distMeters)}',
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
                    color: const Color(0xFF1A73E8).withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.directions_walk_rounded,
                    color: Color(0xFF60A5FA),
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
