import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/cached_tile_provider.dart';
import '../widgets/glowing_bus_marker.dart';
import '../widgets/driver_updates_list.dart';
import '../utils/driver_history_helper.dart';
import 'driver_hub_screen.dart';

class DriverTransmitterScreen extends StatefulWidget {
  final Map<String, dynamic> driverProfile;
  final Map<String, dynamic> busAssignment;

  const DriverTransmitterScreen({
    super.key,
    required this.driverProfile,
    required this.busAssignment,
  });

  @override
  State<DriverTransmitterScreen> createState() => _DriverTransmitterScreenState();
}

class _DriverTransmitterScreenState extends State<DriverTransmitterScreen> {
  static const _settingsChannel = MethodChannel('com.sistcap.bus/settings');

  final MapController _mapController = MapController();
  StreamSubscription<Position>? _positionSub;
  Timer? _heartbeatTimer;
  Timer? _clockTimer;

  Position? _lastPosition;
  DateTime? _lastMovedFixAt;
  final DateTime _tripStartedAt = DateTime.now();

  bool _isTransmitting = false;
  bool _isPaused = false;
  String? _gpsError;
  int _pingsSent = 0;
  DateTime? _lastSyncAt;
  bool _hasStartedDoc = false;

  double _liveSpeedKmh = 0.0;
  double _maxSpeedKmh = 0.0;
  double _totalDistanceMeters = 0.0;
  Duration _tripDuration = Duration.zero;

  String get _busId {
    final raw = (widget.busAssignment['busId'] ??
            widget.busAssignment['passId'] ??
            widget.busAssignment['busNumber'] ??
            'bus_unknown')
        .toString()
        .trim();
    final safe = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return safe.isEmpty ? 'byod_bus' : 'byod_$safe';
  }

  String get _busNumber => widget.busAssignment['busNumber']?.toString().trim() ?? 'BUS';
  String get _busDisplayLabel {
    final upper = _busNumber.toUpperCase();
    return upper.startsWith('BUS') ? _busNumber : 'BUS $_busNumber';
  }

  String get _routeTitle => widget.busAssignment['routeTitle']?.toString().trim() ?? '';
  String get _vehicleNumber => widget.busAssignment['vehicleNumber']?.toString().trim() ?? '';
  String get _timing => widget.busAssignment['timing']?.toString().trim() ?? '';
  String get _passId => widget.busAssignment['passId']?.toString().trim() ?? '';

  String get _driverName => widget.driverProfile['name']?.toString().trim() ?? 'Driver';
  String get _driverPhone => widget.driverProfile['phone']?.toString().trim() ?? '';
  int get _driverAge {
    final raw = widget.driverProfile['age'];
    if (raw is int) return raw.clamp(16, 100);
    return (int.tryParse(raw?.toString() ?? '') ?? 25).clamp(16, 100);
  }

  @override
  void initState() {
    super.initState();
    _persistActiveSession(true);
    _setKeepScreenOn(true);
    _startGpsTransmission();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {
          _tripDuration = DateTime.now().difference(_tripStartedAt);
        });
      }
    });
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _heartbeatTimer?.cancel();
    _clockTimer?.cancel();
    _mapController.dispose();
    _setKeepScreenOn(false);
    super.dispose();
  }

  Future<void> _setKeepScreenOn(bool enable) async {
    try {
      await _settingsChannel.invokeMethod('setKeepScreenOn', {'enable': enable});
    } catch (_) {}
  }

  Future<void> _persistActiveSession(bool active) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('driver_session_active', active);
    await prefs.setString('driver_profile', jsonEncode(widget.driverProfile));
    await prefs.setString('driver_bus_assignment', jsonEncode(widget.busAssignment));
  }

  Future<void> _startGpsTransmission() async {
    if (mounted) {
      setState(() {
        _isPaused = false;
        _gpsError = null;
      });
    }

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() {
            _isTransmitting = false;
            _gpsError = 'GPS is turned off. Enable Location Services to transmit bus GPS.';
          });
        }
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _isTransmitting = false;
            _gpsError = 'Location permission denied. Allow location access in GPS Settings.';
          });
        }
        return;
      }

      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        await _publishLocation(lastKnown, isHeartbeat: false);
      }

      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      await _publishLocation(current, isHeartbeat: false);

      await _positionSub?.cancel();
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 2,
        ),
      ).listen(
        (pos) {
          if (!_isPaused) {
            _publishLocation(pos, isHeartbeat: false);
          }
        },
        onError: (e) {
          if (mounted) {
            setState(() {
              _isTransmitting = false;
              _gpsError = 'GPS stream interrupted: $e';
            });
          }
        },
      );

      // Periodic heartbeat every 5s so stationary buses remain live in Admin Dashboard
      _heartbeatTimer?.cancel();
      _heartbeatTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!_isPaused && _lastPosition != null) {
          _publishLocation(_lastPosition!, isHeartbeat: true);
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _isTransmitting = false;
          _gpsError = 'Unable to start GPS transmitter: $e';
        });
      }
    }
  }

  Future<void> _publishLocation(Position pos, {required bool isHeartbeat}) async {
    if (_isPaused) return;

    double computedSpeedKmh =
        (pos.speed.isFinite && pos.speed > 0.25) ? (pos.speed * 3.6).clamp(0.0, 300.0) : 0.0;
    double deltaMeters = 0.0;
    final now = DateTime.now();

    if (!isHeartbeat && _lastPosition != null) {
      deltaMeters = Geolocator.distanceBetween(
        _lastPosition!.latitude,
        _lastPosition!.longitude,
        pos.latitude,
        pos.longitude,
      );

      if (deltaMeters >= 4.0 && deltaMeters < 1500.0) {
        _totalDistanceMeters += deltaMeters;
        if (computedSpeedKmh <= 0.1 && _lastMovedFixAt != null) {
          final secs = now.difference(_lastMovedFixAt!).inMilliseconds / 1000.0;
          if (secs >= 0.8 && secs <= 30.0) {
            computedSpeedKmh = ((deltaMeters / secs) * 3.6).clamp(0.0, 140.0);
          }
        }
        _lastMovedFixAt = now;
      }
    } else {
      _lastMovedFixAt ??= now;
    }

    if (isHeartbeat && computedSpeedKmh <= 0.1) {
      computedSpeedKmh = 0.0;
    }

    final heading = (pos.heading.isFinite && pos.heading >= 0 && pos.heading <= 360) ? pos.heading : -1.0;
    final accuracy = (pos.accuracy.isFinite && pos.accuracy >= 0) ? pos.accuracy.clamp(0.0, 5000.0) : 0.0;

    try {
      final docRef = FirebaseFirestore.instance.collection('live_buses').doc(_busId);
      final payload = <String, dynamic>{
        'busId': _busId,
        'passId': _passId,
        'busNumber': _busNumber,
        'routeTitle': _routeTitle,
        'vehicleNumber': _vehicleNumber,
        'timing': _timing,
        'driverName': _driverName,
        'driverPhone': _driverPhone,
        'driverAge': _driverAge,
        'lat': pos.latitude,
        'lng': pos.longitude,
        'speed': double.parse(computedSpeedKmh.toStringAsFixed(1)),
        'heading': heading,
        'accuracy': double.parse(accuracy.toStringAsFixed(1)),
        'isLive': true,
        'source': 'byod_phone',
        'lastPingMs': now.millisecondsSinceEpoch,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (!_hasStartedDoc) {
        payload['startedAt'] = FieldValue.serverTimestamp();
        _hasStartedDoc = true;
      }

      await docRef.set(payload, SetOptions(merge: true));

      if (!mounted) return;
      setState(() {
        _lastPosition = pos;
        _liveSpeedKmh = computedSpeedKmh;
        if (computedSpeedKmh > _maxSpeedKmh) _maxSpeedKmh = computedSpeedKmh;
        _isTransmitting = true;
        _gpsError = null;
        _pingsSent += 1;
        _lastSyncAt = now;
      });

      try {
        _mapController.move(LatLng(pos.latitude, pos.longitude), _mapController.camera.zoom);
      } catch (_) {}
    } catch (e) {
      if (mounted) {
        setState(() => _gpsError = 'Cloud sync error: $e');
      }
    }
  }

  Future<void> _togglePause() async {
    if (_isPaused) {
      await _startGpsTransmission();
      return;
    }

    setState(() {
      _isPaused = true;
      _isTransmitting = false;
      _liveSpeedKmh = 0.0;
    });
    _heartbeatTimer?.cancel();
    await _positionSub?.cancel();

    try {
      await FirebaseFirestore.instance.collection('live_buses').doc(_busId).set({
        'isLive': false,
        'lastPingMs': DateTime.now().millisecondsSinceEpoch,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  Future<void> _saveTripAndExit({bool skipConfirmWhenPaused = false}) async {
    if (!skipConfirmWhenPaused || !_isPaused) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('End Bus Trip?'),
          content: Text('This will stop GPS transmission and mark $_busDisplayLabel offline.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay Live')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Stop & Return', style: TextStyle(color: Colors.redAccent)),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }

    _heartbeatTimer?.cancel();
    _clockTimer?.cancel();
    await _positionSub?.cancel();
    await _setKeepScreenOn(false);

    await recordDriverBusUsage(
      widget.busAssignment,
      distanceMeters: _totalDistanceMeters,
      durationSec: _tripDuration.inSeconds,
      pings: _pingsSent,
    );

    try {
      await FirebaseFirestore.instance.collection('live_buses').doc(_busId).set({
        'isLive': false,
        'lastPingMs': DateTime.now().millisecondsSinceEpoch,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('driver_session_active', false);

    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => DriverHubScreen(driverProfile: widget.driverProfile)),
      (route) => false,
    );
  }

  String _formatDuration(Duration d) {
    final hrs = d.inHours;
    final mins = (d.inMinutes % 60).toString().padLeft(2, '0');
    final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
    return hrs > 0 ? '$hrs:$mins:$secs' : '$mins:$secs';
  }

  String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.toStringAsFixed(0)} m';
    return '${(meters / 1000).toStringAsFixed(2)} km';
  }

  @override
  Widget build(BuildContext context) {
    final lat = _lastPosition?.latitude ?? 12.8615;
    final lng = _lastPosition?.longitude ?? 80.0732;
    final accuracyM = _lastPosition != null ? _lastPosition!.accuracy.toStringAsFixed(0) : '—';
    final lastSyncStr = _lastSyncAt != null
        ? '${_lastSyncAt!.hour.toString().padLeft(2, '0')}:${_lastSyncAt!.minute.toString().padLeft(2, '0')}:${_lastSyncAt!.second.toString().padLeft(2, '0')}'
        : 'Starting';

    final statusColor = _isPaused
        ? const Color(0xFFFF9500)
        : (_isTransmitting ? const Color(0xFF34C759) : const Color(0xFFFF3B30));
    final statusLabel = _isPaused
        ? 'PAUSED'
        : (_isTransmitting ? 'LIVE GPS' : 'CONNECTING');

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _saveTripAndExit(skipConfirmWhenPaused: true);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0E14),
        body: SafeArea(
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
            children: [
              // Sleek Top Header Bar with Back button + Live status + Updates + Timer + GPS Settings
              Row(
                children: [
                  InkWell(
                    onTap: () => _saveTripAndExit(skipConfirmWhenPaused: true),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: const Color(0xFF161B24),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 16),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: statusColor.withValues(alpha: 0.5)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: statusColor.withValues(alpha: 0.7), blurRadius: 6)],
                          ),
                        ),
                        const SizedBox(width: 7),
                        Text(
                          '$statusLabel · $_busDisplayLabel',
                          style: TextStyle(
                            color: statusColor,
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFF161B24),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.timer_outlined, color: Colors.white70, size: 14),
                        const SizedBox(width: 4),
                        Text(
                          _formatDuration(_tripDuration),
                          style: const TextStyle(
                            color: Colors.white,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance.collection('driver_notifications').snapshots(),
                    builder: (context, notifSnap) {
                      final count = notifSnap.data?.docs.length ?? 0;
                      return InkWell(
                        onTap: () => showDriverUpdatesSheet(context, currentBusNumber: _busNumber),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: const Color(0xFF161B24),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              const Icon(Icons.campaign_outlined, color: Color(0xFF5AC8FA), size: 19),
                              if (count > 0)
                                Positioned(
                                  top: 5,
                                  right: 5,
                                  child: Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFFFF453A),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: () async {
                      try {
                        await _settingsChannel.invokeMethod('openLocationSettings');
                      } catch (_) {}
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: const Color(0xFF161B24),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: const Icon(Icons.tune_rounded, color: Colors.white70, size: 18),
                    ),
                  ),
                ],
              ),

              if (_gpsError != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
                  ),
                  child: Text(
                    _gpsError!,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],

              const SizedBox(height: 12),

              // Hero Live Map with Overlaid Speedometer & Recenter Button
              Container(
                height: 205,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white12),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  children: [
                    FlutterMap(
                      mapController: _mapController,
                      options: MapOptions(
                        initialCenter: LatLng(lat, lng),
                        initialZoom: 16,
                      ),
                      children: [
                        TileLayer(
                          urlTemplate: 'https://mt{s}.google.com/vt/lyrs=m&x={x}&y={y}&z={z}',
                          subdomains: const ['0', '1', '2', '3'],
                          tileProvider: CachedTileProvider(),
                          maxNativeZoom: 19,
                        ),
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: LatLng(lat, lng),
                              width: 106,
                              height: 106,
                              child: GlowingBusMarker(isStale: !_isTransmitting),
                            ),
                          ],
                        ),
                      ],
                    ),

                    // Floating Speedometer Pill (Top Right)
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.82),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.speed_rounded, color: Color(0xFF5AC8FA), size: 16),
                            const SizedBox(width: 6),
                            Text(
                              '${_liveSpeedKmh.toStringAsFixed(1)} km/h',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Re-center Button (Bottom Right)
                    Positioned(
                      bottom: 12,
                      right: 12,
                      child: InkWell(
                        onTap: () {
                          try {
                            _mapController.move(LatLng(lat, lng), 16.5);
                          } catch (_) {}
                        },
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.82),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: const Icon(Icons.my_location_rounded, color: Colors.white, size: 18),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // Unified Bus & Attached Driver Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF141821),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                          decoration: BoxDecoration(
                            color: const Color(0xFF007AFF).withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _busDisplayLabel,
                            style: const TextStyle(
                              color: Color(0xFF5AC8FA),
                              fontWeight: FontWeight.w900,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        if (_vehicleNumber.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _vehicleNumber,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w600, fontSize: 12.5),
                            ),
                          ),
                        ] else
                          const Spacer(),
                        if (_timing.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _timing,
                              style: const TextStyle(color: Colors.white60, fontSize: 11.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                      ],
                    ),
                    if (_routeTitle.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        _routeTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w700),
                      ),
                    ],
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Divider(color: Colors.white10, height: 1),
                    ),
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: Colors.white10,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            _driverName.isNotEmpty ? _driverName[0].toUpperCase() : 'D',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _driverName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '📞 $_driverPhone · Age $_driverAge',
                                style: const TextStyle(color: Colors.white60, fontSize: 12.5),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'Pings $_pingsSent',
                            style: const TextStyle(color: Colors.white70, fontSize: 11.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // 2x2 Telemetry Metrics Grid
              Row(
                children: [
                  Expanded(
                    child: _metricCard(
                      icon: Icons.speed_rounded,
                      accent: const Color(0xFF5AC8FA),
                      label: 'Live Speed',
                      value: '${_liveSpeedKmh.toStringAsFixed(1)} km/h',
                      sub: 'Max ${_maxSpeedKmh.toStringAsFixed(1)} km/h',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _metricCard(
                      icon: Icons.route_rounded,
                      accent: const Color(0xFF34C759),
                      label: 'Distance',
                      value: _formatDistance(_totalDistanceMeters),
                      sub: 'Elapsed ${_formatDuration(_tripDuration)}',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _metricCard(
                      icon: Icons.gps_fixed_rounded,
                      accent: const Color(0xFFFF9500),
                      label: 'GPS Accuracy',
                      value: '±$accuracyM m',
                      sub: _lastPosition != null ? 'High Precision' : 'Acquiring...',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _metricCard(
                      icon: Icons.cloud_done_rounded,
                      accent: const Color(0xFFAF52DE),
                      label: 'Last Cloud Sync',
                      value: lastSyncStr,
                      sub: _isTransmitting ? 'Admin Synced' : 'Standby',
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF141821),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white10),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.location_on_outlined, color: Colors.white54, size: 15),
                    const SizedBox(width: 6),
                    Text(
                      _lastPosition != null
                          ? '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}'
                          : 'Acquiring GPS coordinates...',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontFamily: 'monospace',
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            decoration: const BoxDecoration(
              color: Color(0xFF0B0E14),
              border: Border(top: BorderSide(color: Colors.white10)),
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: ElevatedButton.icon(
                    onPressed: _togglePause,
                    icon: Icon(_isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 20),
                    label: Text(
                      _isPaused ? 'Resume GPS' : 'Pause GPS',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isPaused ? const Color(0xFF34C759) : const Color(0xFFFF9500),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    onPressed: () => _saveTripAndExit(skipConfirmWhenPaused: true),
                    icon: const Icon(Icons.stop_circle_outlined, size: 19),
                    label: const Text(
                      'End Trip',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2B1418),
                      foregroundColor: const Color(0xFFFF453A),
                      elevation: 0,
                      side: BorderSide(color: const Color(0xFFFF453A).withValues(alpha: 0.45)),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _metricCard({
    required IconData icon,
    required Color accent,
    required String label,
    required String value,
    required String sub,
  }) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: const Color(0xFF141821),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: accent, size: 17),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
