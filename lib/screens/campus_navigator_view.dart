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

class _PlaceStyle {
  final IconData icon;
  final Color color;

  const _PlaceStyle(this.icon, this.color);
}

/// High-performance 2-layer (Default & Satellite) Sathyabama Campus Navigator.
///
/// Key optimizations:
/// - Zero block tags at overview zoom (`zoom < 16.5`) so zooming from top is effortless.
/// - Viewport-culled markers (renders only up to ~18 visible places on screen).
/// - Event-driven updates (never rebuilds MarkerLayer mid-drag or mid-pinch).
/// - Distinct place logos & color badges per department, hostel, road, and facility.
class CampusNavigatorView extends StatefulWidget {
  const CampusNavigatorView({super.key});

  @override
  State<CampusNavigatorView> createState() => _CampusNavigatorViewState();
}

class _CampusNavigatorViewState extends State<CampusNavigatorView> {
  static const LatLng _campusOverviewCenter = LatLng(12.8728, 80.2208);
  static const double _campusOverviewZoom = 16.1;
  static const double _revealLabelsZoom = 16.5;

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
    'AUDI',
  };

  static const Set<String> _tier2ShortCodes = {
    'BLK-1',
    'ECE',
    'EEE',
    'MECH',
    'BIO',
    'BIO-W',
    'LAW',
    'ARCH',
    'PHARM',
    'IRC',
    'SPORT',
    'CRB-2',
    'CRB-3',
    'CRB-4',
    'CRB-5',
    'CRB-6',
    'CRB-7',
    'BLD-11',
    'BLD-23',
    'BLD-A1',
    'BLD-A4',
    'BLK-12',
    'BLK-20',
    'BLK-23',
    'HOSTEL',
    'MESS',
    'BANK',
    'ROAD',
  };

  final CampusMapService _service = CampusMapService();
  final MapController _mapController = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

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
    _currentZoom = _campusOverviewZoom;
    _bumpOverlay();
  }

  void _centerOnStudentOrCampus() {
    if (_isStudentNearCampus) {
      _mapController.move(
        LatLng(_userGpsLocation!.lat, _userGpsLocation!.lng),
        17.6,
      );
      _currentZoom = 17.6;
      _bumpOverlay();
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
      final targetZoom = math.max(_currentZoom, 17.6);
      _mapController.move(LatLng(block.lat, block.lng), targetZoom);
      _currentZoom = targetZoom;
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
    if (_tier1ShortCodes.contains(block.shortCode)) return 90;
    if (_tier2ShortCodes.contains(block.shortCode)) return 65;
    if (block.shortCode == 'ROAD') return 45;
    return 40;
  }

  /// Viewport-culled, zoom-gated marker selection:
  /// - Zero tags loaded at top overview (`zoom < 16.5`, unless filtered/selected)
  /// - Loads ONLY up to 18 pins inside the active screen bounds ("don't load all at once")
  List<CampusBlock> _visibleViewportBlocks() {
    if (!_assetsLoaded) return const [];
    final all = _service.blocks;
    final hasFilter = _selectedCategory != 'All' || _searchQuery.isNotEmpty;
    final zoom = _currentZoom;

    // Overview ("not from the top"): keep map crisp with only selected/route pin.
    if (zoom < _revealLabelsZoom && !hasFilter) {
      return all.where((b) {
        return b.id == _selectedBlock?.id ||
            b.id == _activeRoute?.destination.id ||
            b.isEvent;
      }).toList(growable: false);
    }

    LatLngBounds? paddedViewport;
    try {
      final rawBounds = _mapController.camera.visibleBounds;
      paddedViewport = LatLngBounds(
        LatLng(rawBounds.south - 0.00035, rawBounds.west - 0.00035),
        LatLng(rawBounds.north + 0.00035, rawBounds.east + 0.00035),
      );
    } catch (_) {
      // Camera not laid out yet on first frame; allow fallback pass.
    }

    final candidates = <CampusBlock>[];
    for (final b in all) {
      final isPinned = b.id == _selectedBlock?.id ||
          b.id == _activeRoute?.destination.id ||
          b.isEvent;

      if (!isPinned) {
        if (_selectedCategory != 'All' &&
            b.category.toLowerCase() != _selectedCategory.toLowerCase()) {
          continue;
        }
        if (_searchQuery.isNotEmpty && !b.matchesQuery(_searchQuery)) {
          continue;
        }
        if (b.name.startsWith('Campus Building ') && zoom < 18.2 && !hasFilter) {
          continue;
        }
        if (paddedViewport != null &&
            !paddedViewport.contains(LatLng(b.lat, b.lng))) {
          continue;
        }
      }
      candidates.add(b);
    }

    candidates.sort(
      (a, b) => _priorityForBlock(b).compareTo(_priorityForBlock(a)),
    );

    final maxVisibleOnScreen = hasFilter ? 24 : (zoom >= 17.5 ? 20 : 14);
    final minSpacingMeters = hasFilter ? 0.0 : (zoom < 17.3 ? 22.0 : 10.0);

    final placed = <CampusBlock>[];
    for (final block in candidates) {
      if (placed.length >= maxVisibleOnScreen) break;
      final isPinned = block.id == _selectedBlock?.id ||
          block.id == _activeRoute?.destination.id ||
          block.isEvent;

      if (!isPinned && minSpacingMeters > 0) {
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

  /// Distinct place-related logo & color per campus facility type.
  _PlaceStyle _badgeStyleForBlock(CampusBlock block) {
    final code = block.shortCode.toUpperCase();
    final lower = '${block.name} ${block.departments}'.toLowerCase();
    final cat = block.category.toLowerCase();

    if (code == 'CSE' || lower.contains('computer')) {
      return const _PlaceStyle(Icons.laptop_mac_rounded, Color(0xFF2563EB));
    }
    if (code == 'ECE' || code == 'EEE' || lower.contains('electronic')) {
      return const _PlaceStyle(Icons.memory_rounded, Color(0xFF4F46E5));
    }
    if (code.startsWith('MECH') ||
        lower.contains('mechanical') ||
        lower.contains('machine')) {
      return const _PlaceStyle(
        Icons.precision_manufacturing_rounded,
        Color(0xFF0284C7),
      );
    }
    if (code.startsWith('BIO') ||
        lower.contains('bio') ||
        lower.contains('chemical')) {
      return const _PlaceStyle(Icons.biotech_rounded, Color(0xFF0D9488));
    }
    if (code == 'ARCH' ||
        lower.contains('architecture') ||
        lower.contains('fashion')) {
      return const _PlaceStyle(Icons.architecture_rounded, Color(0xFF9333EA));
    }
    if (code == 'LIB' || lower.contains('library')) {
      return const _PlaceStyle(Icons.menu_book_rounded, Color(0xFF0369A1));
    }
    if (code == 'RP' || code == 'IRC' || cat == 'research') {
      return const _PlaceStyle(Icons.science_rounded, Color(0xFF0F766E));
    }
    if (code == 'DENTAL' || lower.contains('dental')) {
      return const _PlaceStyle(Icons.medical_services_rounded, Color(0xFFDC2626));
    }
    if (code == 'PHARM' || lower.contains('pharmacy') || lower.contains('nursing')) {
      return const _PlaceStyle(Icons.local_pharmacy_rounded, Color(0xFFE11D48));
    }
    if (code == 'LAW' || lower.contains('law')) {
      return const _PlaceStyle(Icons.gavel_rounded, Color(0xFF78350F));
    }
    if (code == 'BANK' || lower.contains('bank') || lower.contains('atm')) {
      return const _PlaceStyle(Icons.currency_rupee_rounded, Color(0xFF059669));
    }
    if (code == 'MESS' || lower.contains('mess') || lower.contains('dining')) {
      return const _PlaceStyle(Icons.restaurant_rounded, Color(0xFFDB2777));
    }
    if (code == 'SPORT' ||
        lower.contains('stadium') ||
        lower.contains('basket')) {
      return const _PlaceStyle(Icons.sports_basketball_rounded, Color(0xFF16A34A));
    }
    if (code == 'AUDI' || lower.contains('auditorium')) {
      return const _PlaceStyle(Icons.theater_comedy_rounded, Color(0xFFB45309));
    }
    if (code == 'BUS' || lower.contains('bus bay')) {
      return const _PlaceStyle(Icons.directions_bus_rounded, Color(0xFFEA580C));
    }
    if (code.startsWith('GATE') || lower.contains('gate')) {
      return const _PlaceStyle(Icons.security_rounded, Color(0xFF334155));
    }
    if (code == 'ROAD' ||
        lower.contains('walk') ||
        lower.contains(' rd')) {
      return const _PlaceStyle(Icons.signpost_rounded, Color(0xFF475569));
    }
    if (cat == 'hostel') {
      return const _PlaceStyle(Icons.king_bed_rounded, Color(0xFFD97706));
    }
    if (cat == 'admin' || code == 'ADMIN' || code == 'COE') {
      return const _PlaceStyle(Icons.account_balance_rounded, Color(0xFF6D28D9));
    }
    if (code.startsWith('CRB') || code.startsWith('BLD') || code.startsWith('BLK')) {
      return const _PlaceStyle(Icons.apartment_rounded, Color(0xFF1D4ED8));
    }
    return _PlaceStyle(Icons.school_rounded, _parseHexColor(block.color));
  }

  void _handleMapEvent(MapEvent event) {
    final prevZoom = _currentZoom;
    _currentZoom = event.camera.zoom;

    final crossedReveal =
        (prevZoom < _revealLabelsZoom) != (_currentZoom < _revealLabelsZoom);

    // Update overlay cleanly at gesture settle (plus right when crossing 16.5)
    // so dragging & pinching never stutter rebuilding Flutter Marker widgets.
    if (crossedReveal ||
        event is MapEventMoveEnd ||
        event is MapEventFlingAnimationEnd ||
        event is MapEventDoubleTapZoomEnd ||
        event is MapEventScrollWheelZoom) {
      _bumpOverlay();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isSatellite = _tileStyle == _CampusTileStyle.satellite;
    final searchResults = _service.searchBlocks(
      query: _searchQuery,
      category: _selectedCategory,
      userLocation: _effectiveOrigin,
    );

    final navBarClearance = MediaQuery.paddingOf(context).bottom + 94;

    return Stack(
      children: [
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
                onMapEvent: _handleMapEvent,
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

                ValueListenableBuilder<int>(
                  valueListenable: _overlayRevision,
                  builder: (context, _, _) {
                    final visibleBlocks = _visibleViewportBlocks();

                    return Stack(
                      children: [
                        if (_cachedBoundaryLatLngs.isNotEmpty)
                          PolylineLayer(
                            polylines: [
                              if (isSatellite)
                                Polyline(
                                  points: _cachedBoundaryLatLngs,
                                  color: Colors.black.withValues(alpha: 0.45),
                                  strokeWidth: 6.0,
                                ),
                              Polyline(
                                points: _cachedBoundaryLatLngs,
                                color: isSatellite
                                    ? Colors.white.withValues(alpha: 0.95)
                                    : const Color(0xFF111827)
                                        .withValues(alpha: 0.90),
                                strokeWidth: 4.0,
                              ),
                            ],
                          ),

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

                        if (visibleBlocks.isNotEmpty || _userGpsLocation != null)
                          MarkerLayer(
                            markers: [
                              ...visibleBlocks.map((block) {
                                final isSelected =
                                    block.id == _selectedBlock?.id ||
                                    block.id == _activeRoute?.destination.id;
                                final placeStyle = _badgeStyleForBlock(block);
                                final badgeColor = isSelected
                                    ? const Color(0xFFEA4335)
                                    : placeStyle.color;

                                return Marker(
                                  point: LatLng(block.lat, block.lng),
                                  width: 148,
                                  height: 30,
                                  alignment: Alignment.center,
                                  child: GestureDetector(
                                    onTap: () => _selectBlock(block),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.fromLTRB(
                                          3,
                                          3,
                                          8,
                                          3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isSelected
                                              ? const Color(0xFF0F172A)
                                              : (isSatellite
                                                  ? const Color(0xFF0F172A)
                                                      .withValues(alpha: 0.92)
                                                  : Colors.white
                                                      .withValues(alpha: 0.96)),
                                          borderRadius:
                                              BorderRadius.circular(16),
                                          border: Border.all(
                                            color: isSelected
                                                ? Colors.white
                                                : badgeColor
                                                    .withValues(alpha: 0.55),
                                            width: isSelected ? 1.5 : 1.0,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                              width: 20,
                                              height: 20,
                                              decoration: BoxDecoration(
                                                color: badgeColor,
                                                shape: BoxShape.circle,
                                              ),
                                              child: Icon(
                                                placeStyle.icon,
                                                size: 12,
                                                color: Colors.white,
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                            Flexible(
                                              child: Text(
                                                block.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize:
                                                      isSelected ? 11.0 : 10.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: (isSelected ||
                                                          isSatellite)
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
                  hintText: 'Search blocks, roads, CSE, Library, Gate...',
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
    final visible = results.take(24).toList();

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
                  final placeStyle = _badgeStyleForBlock(block);

                  return ListTile(
                    dense: true,
                    onTap: () => _selectBlock(block),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: placeStyle.color.withValues(alpha: 0.14),
                      child: Icon(
                        placeStyle.icon,
                        size: 17,
                        color: placeStyle.color,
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
                ? 'Offline Ready · Zoom in to view block tags'
                : 'Zoom in to see campus blocks & logos',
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
    final placeStyle = _badgeStyleForBlock(block);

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
                    color: placeStyle.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(placeStyle.icon, size: 13, color: placeStyle.color),
                      const SizedBox(width: 5),
                      Text(
                        '${block.shortCode} · ${block.category}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: placeStyle.color,
                        ),
                      ),
                    ],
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
