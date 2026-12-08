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

  Position? _lastPosition;
  bool _isTransmitting = false;
  bool _isPaused = false;
  String? _gpsError;
  int _pingsSent = 0;
  DateTime? _lastSyncAt;
  bool _hasStartedDoc = false;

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
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _heartbeatTimer?.cancel();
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
            _gpsError = 'Location permission denied. Allow location access in App Settings.';
          });
        }
        return;
      }

      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        await _publishLocation(lastKnown);
      }

      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      await _publishLocation(current);

      await _positionSub?.cancel();
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 3,
        ),
      ).listen(
        (pos) {
          if (!_isPaused) {
            _publishLocation(pos);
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
          _publishLocation(_lastPosition!);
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

  Future<void> _publishLocation(Position pos) async {
    if (_isPaused) return;

    final speedKmh = (pos.speed.isFinite && pos.speed >= 0) ? (pos.speed * 3.6).clamp(0.0, 300.0) : 0.0;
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
        'speed': double.parse(speedKmh.toStringAsFixed(1)),
        'heading': heading,
        'accuracy': double.parse(accuracy.toStringAsFixed(1)),
        'isLive': true,
        'source': 'byod_phone',
        'lastPingMs': DateTime.now().millisecondsSinceEpoch,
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
        _isTransmitting = true;
        _gpsError = null;
        _pingsSent += 1;
        _lastSyncAt = DateTime.now();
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

  Future<void> _endTripAndExit() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop Bus Transmitter?'),
        content: Text('This will mark $_busNumber offline on the Admin Dashboard and student map.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep Live')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Stop & Exit', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    _heartbeatTimer?.cancel();
    await _positionSub?.cancel();
    await _setKeepScreenOn(false);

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
    Navigator.of(context).pushNamedAndRemoveUntil('/login', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    final lat = _lastPosition?.latitude ?? 12.8615;
    final lng = _lastPosition?.longitude ?? 80.0732;
    final speedKmh = _lastPosition != null && _lastPosition!.speed >= 0
        ? (_lastPosition!.speed * 3.6).toStringAsFixed(1)
        : '0.0';
    final accuracyM = _lastPosition != null ? _lastPosition!.accuracy.toStringAsFixed(0) : '—';
    final lastSyncStr = _lastSyncAt != null
        ? '${_lastSyncAt!.hour.toString().padLeft(2, '0')}:${_lastSyncAt!.minute.toString().padLeft(2, '0')}:${_lastSyncAt!.second.toString().padLeft(2, '0')}'
        : 'Starting...';

    final statusColor = _isPaused
        ? const Color(0xFFFF9500)
        : (_isTransmitting ? const Color(0xFF34C759) : const Color(0xFFFF3B30));
    final statusLabel = _isPaused
        ? 'TRANSMISSION PAUSED'
        : (_isTransmitting ? 'TRANSMITTING LIVE GPS' : 'CONNECTING GPS...');

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _endTripAndExit();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0E1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0E1117),
          elevation: 0,
          automaticallyImplyLeading: false,
          title: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: statusColor.withValues(alpha: 0.65), blurRadius: 8)],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'BYOD Transmitter · $_busNumber',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: _endTripAndExit,
              icon: const Icon(Icons.power_settings_new_rounded, color: Colors.redAccent, size: 19),
              label: const Text('End Trip', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            // Live Status Banner
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: statusColor.withValues(alpha: 0.5), width: 1.2),
              ),
              child: Row(
                children: [
                  Icon(
                    _isTransmitting ? Icons.cell_tower_rounded : Icons.gps_not_fixed_rounded,
                    color: statusColor,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          statusLabel,
                          style: TextStyle(
                            color: statusColor,
                            fontWeight: FontWeight.w900,
                            fontSize: 13,
                            letterSpacing: 0.7,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _gpsError ??
                              'Your phone is acting as the live GPS beacon for $_busNumber on Admin & Student maps.',
                          style: const TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.35),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Live Mini Map
            Container(
              height: 210,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white12),
              ),
              clipBehavior: Clip.antiAlias,
              child: FlutterMap(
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
                        width: 110,
                        height: 110,
                        child: GlowingBusMarker(isStale: !_isTransmitting),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Bus + Attached Driver Profile Card
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: const Color(0xFF171B24),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF007AFF).withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _busNumber,
                          style: const TextStyle(
                            color: Color(0xFF5AC8FA),
                            fontWeight: FontWeight.w900,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      if (_vehicleNumber.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          _vehicleNumber,
                          style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ],
                      const Spacer(),
                      Text(
                        'Pings: $_pingsSent',
                        style: const TextStyle(color: Colors.white54, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                  if (_routeTitle.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      _routeTitle,
                      style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ],
                  if (_timing.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text('Timing: $_timing', style: const TextStyle(color: Colors.white60, fontSize: 12.5)),
                  ],
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(color: Colors.white12, height: 1),
                  ),
                  const Text(
                    'ATTACHED DRIVER PROFILE',
                    style: TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: Colors.white10,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          _driverName.isNotEmpty ? _driverName[0].toUpperCase() : 'D',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 20),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _driverName,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15.5),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '📞 $_driverPhone · Age $_driverAge',
                              style: const TextStyle(color: Colors.white70, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Telemetry Grid
            Row(
              children: [
                Expanded(child: _statTile('Speed', '$speedKmh km/h', Icons.speed_rounded)),
                const SizedBox(width: 10),
                Expanded(child: _statTile('Accuracy', '±$accuracyM m', Icons.gps_fixed_rounded)),
                const SizedBox(width: 10),
                Expanded(child: _statTile('Last Sync', lastSyncStr, Icons.cloud_done_rounded)),
              ],
            ),

            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF171B24),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white12),
              ),
              child: Text(
                _lastPosition != null
                    ? 'Coordinates: ${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}'
                    : 'Acquiring GPS fix...',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontFamily: 'monospace',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),

            const SizedBox(height: 18),

            // Controls
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _togglePause,
                    icon: Icon(_isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                    label: Text(
                      _isPaused ? 'Resume GPS' : 'Pause GPS',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isPaused ? const Color(0xFF34C759) : const Color(0xFFFF9500),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      try {
                        await _settingsChannel.invokeMethod('openLocationSettings');
                      } catch (_) {}
                    },
                    icon: const Icon(Icons.settings_rounded, size: 18),
                    label: const Text('GPS Settings', style: TextStyle(fontWeight: FontWeight.w700)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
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

  Widget _statTile(String label, String value, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF171B24),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: const Color(0xFF5AC8FA), size: 18),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
        ],
      ),
    );
  }
}
