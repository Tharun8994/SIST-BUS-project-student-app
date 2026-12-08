import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../widgets/cached_tile_provider.dart';
import '../utils/image_base64_helper.dart';

class BusRequestScreen extends StatefulWidget {
  final Map<String, dynamic> userData;

  const BusRequestScreen({super.key, required this.userData});

  @override
  State<BusRequestScreen> createState() => _BusRequestScreenState();
}

class _BusRequestScreenState extends State<BusRequestScreen> {
  static const double _clusterRadiusMeters = 1000.0;
  static const int _allocationThreshold = 20;

  final _locationCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  final MapController _miniMapController = MapController();

  Position? _currentPosition;
  bool _isLocating = true;
  String? _locationError;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _fetchCurrentLocation();
  }

  @override
  void dispose() {
    _locationCtrl.dispose();
    _noteCtrl.dispose();
    _miniMapController.dispose();
    super.dispose();
  }

  String get _currentUid => FirebaseAuth.instance.currentUser?.uid ?? '';

  Future<void> _fetchCurrentLocation() async {
    if (mounted) {
      setState(() {
        _isLocating = true;
        _locationError = null;
      });
    }

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() {
            _isLocating = false;
            _locationError = 'Location services are turned off. Please enable GPS to send a bus request.';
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
            _isLocating = false;
            _locationError = 'Location permission is required so Admin can group nearby students within 1 km.';
          });
        }
        return;
      }

      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && mounted && _currentPosition == null) {
        setState(() => _currentPosition = lastKnown);
      }

      final fresh = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      if (!mounted) return;
      setState(() {
        _currentPosition = fresh;
        _isLocating = false;
      });
      try {
        _miniMapController.move(LatLng(fresh.latitude, fresh.longitude), 14.5);
      } catch (_) {}
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLocating = false;
        if (_currentPosition == null) {
          _locationError = 'Could not get GPS location. Tap Refresh GPS and try again.';
        }
      });
    }
  }

  Future<void> _submitBusRequest(List<QueryDocumentSnapshot> allDocs) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please sign in again to send a bus request.')),
      );
      return;
    }

    final hasActivePending = allDocs.any((d) {
      final data = d.data() as Map<String, dynamic>;
      return data['requesterUid'] == uid && data['status'] == 'Pending';
    });
    if (hasActivePending) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You already have an active pending bus request.')),
      );
      return;
    }

    if (_currentPosition == null) {
      await _fetchCurrentLocation();
      if (_currentPosition == null) return;
    }

    setState(() => _isSubmitting = true);
    try {
      final profile = extractPublicProfileSnapshot(
        userData: widget.userData,
        uid: uid,
        fallbackRole: 'student',
      );

      final lat = _currentPosition!.latitude;
      final lng = _currentPosition!.longitude;
      final customLabel = _locationCtrl.text.trim();
      final label = customLabel.isNotEmpty
          ? customLabel
          : '${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}';

      await FirebaseFirestore.instance.collection('bus_requests').add({
        'requesterUid': uid,
        'requesterName': profile['name']!,
        'requesterRole': profile['role'] == 'staff' ? 'staff' : 'student',
        'requesterRegNo': profile['regNo']!,
        'requesterDepartment': profile['department']!,
        'requesterYear': profile['year']!,
        'requesterPhoto': profile['photo']!,
        'lat': lat,
        'lng': lng,
        'locationLabel': label,
        'note': _noteCtrl.text.trim(),
        'status': 'Pending',
        'adminMessage': '',
        'allocatedBusNumber': '',
        'respondedBy': '',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;
      _noteCtrl.clear();
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Bus request sent! Admin can now see your 1 km location group.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to send bus request: $e')),
      );
    }
  }

  Future<void> _cancelPendingRequest(String docId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Withdraw Bus Request?'),
        content: const Text('This removes your active request from the 1 km Admin group.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Withdraw', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await FirebaseFirestore.instance.collection('bus_requests').doc(docId).delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Bus request withdrawn.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not withdraw request: $e')),
        );
      }
    }
  }

  int _countNearbyPending(List<QueryDocumentSnapshot> docs, double lat, double lng) {
    int count = 0;
    for (final doc in docs) {
      final data = doc.data() as Map<String, dynamic>;
      if (data['status'] != 'Pending') continue;
      final rLat = (data['lat'] as num?)?.toDouble();
      final rLng = (data['lng'] as num?)?.toDouble();
      if (rLat == null || rLng == null) continue;
      final dist = Geolocator.distanceBetween(lat, lng, rLat, rLng);
      if (dist <= _clusterRadiusMeters) {
        count++;
      }
    }
    return count;
  }

  @override
  Widget build(BuildContext context) {
    final uid = _currentUid;

    return Scaffold(
      backgroundColor: const Color(0xFFF2F2F7),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF2F2F7),
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.black),
        title: const Text(
          'Request Bus',
          style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 19),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh GPS',
            onPressed: _isLocating ? null : _fetchCurrentLocation,
            icon: _isLocating
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                  )
                : const Icon(Icons.my_location_rounded, color: Colors.black),
          ),
        ],
      ),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('bus_requests')
            .orderBy('createdAt', descending: true)
            .snapshots(),
        builder: (context, snapshot) {
          final allDocs = snapshot.data?.docs ?? [];
          final myDocs = allDocs.where((d) {
            final data = d.data() as Map<String, dynamic>;
            return data['requesterUid'] == uid;
          }).toList();

          final activePendingDoc = myDocs.cast<QueryDocumentSnapshot?>().firstWhere(
                (d) => (d?.data() as Map<String, dynamic>?)?['status'] == 'Pending',
                orElse: () => null,
              );

          final activeData = activePendingDoc?.data() as Map<String, dynamic>?;
          final refLat = (activeData?['lat'] as num?)?.toDouble() ?? _currentPosition?.latitude;
          final refLng = (activeData?['lng'] as num?)?.toDouble() ?? _currentPosition?.longitude;
          final nearbyCount = (refLat != null && refLng != null)
              ? _countNearbyPending(allDocs, refLat, refLng)
              : 0;
          final thresholdReached = nearbyCount >= _allocationThreshold;
          final progress = (nearbyCount / _allocationThreshold).clamp(0.0, 1.0);

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              // Mini Map + 1 km Radius Card
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      height: 190,
                      child: (refLat != null && refLng != null)
                          ? FlutterMap(
                              mapController: _miniMapController,
                              options: MapOptions(
                                initialCenter: LatLng(refLat, refLng),
                                initialZoom: 14.5,
                                interactionOptions: const InteractionOptions(
                                  flags: InteractiveFlag.pinchZoom | InteractiveFlag.drag,
                                ),
                              ),
                              children: [
                                TileLayer(
                                  urlTemplate: 'https://mt{s}.google.com/vt/lyrs=m&x={x}&y={y}&z={z}',
                                  subdomains: const ['0', '1', '2', '3'],
                                  tileProvider: CachedTileProvider(),
                                  maxNativeZoom: 19,
                                ),
                                CircleLayer(
                                  circles: [
                                    CircleMarker(
                                      point: LatLng(refLat, refLng),
                                      color: (thresholdReached ? Colors.green : Colors.blueAccent)
                                          .withValues(alpha: 0.14),
                                      borderColor: thresholdReached ? Colors.green : Colors.blueAccent,
                                      borderStrokeWidth: 2,
                                      useRadiusInMeter: true,
                                      radius: _clusterRadiusMeters,
                                    ),
                                  ],
                                ),
                                MarkerLayer(
                                  markers: [
                                    Marker(
                                      point: LatLng(refLat, refLng),
                                      width: 36,
                                      height: 36,
                                      child: const Icon(
                                        Icons.location_on_rounded,
                                        color: Color(0xFF007AFF),
                                        size: 36,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            )
                          : Container(
                              color: const Color(0xFFE9EEF5),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.all(20),
                              child: _isLocating
                                  ? const Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        CircularProgressIndicator(color: Colors.black),
                                        SizedBox(height: 10),
                                        Text('Detecting your GPS location...',
                                            style: TextStyle(fontWeight: FontWeight.w600)),
                                      ],
                                    )
                                  : Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.location_off_rounded, size: 36, color: Colors.redAccent),
                                        const SizedBox(height: 8),
                                        Text(
                                          _locationError ?? 'Location unavailable',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 13, color: Colors.black87),
                                        ),
                                        const SizedBox(height: 10),
                                        ElevatedButton.icon(
                                          onPressed: _fetchCurrentLocation,
                                          icon: const Icon(Icons.refresh_rounded, size: 18),
                                          label: const Text('Retry GPS'),
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: Colors.black,
                                            foregroundColor: Colors.white,
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(12),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: (thresholdReached ? const Color(0xFF34C759) : const Color(0xFF007AFF))
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  thresholdReached
                                      ? '$nearbyCount Requests · 20+ Reached!'
                                      : '$nearbyCount / $_allocationThreshold Requests within 1 km',
                                  style: TextStyle(
                                    color: thresholdReached ? const Color(0xFF248A3D) : const Color(0xFF007AFF),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              if (refLat != null && refLng != null)
                                Text(
                                  '${refLat.toStringAsFixed(4)}, ${refLng.toStringAsFixed(4)}',
                                  style: const TextStyle(fontSize: 11.5, color: Colors.black45, fontWeight: FontWeight.w600),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 8,
                              backgroundColor: Colors.grey.shade200,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                thresholdReached ? const Color(0xFF34C759) : const Color(0xFF007AFF),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            thresholdReached
                                ? '20+ students in your 1 km zone have requested a bus! Admin can allocate a bus now.'
                                : 'Requests from students within 1 km are grouped together for Admin. When 20+ students request from the same 1 km zone, Admin can allocate a bus.',
                            style: const TextStyle(fontSize: 12.5, color: Colors.black54, height: 1.4),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Send Request Card (or Active Pending Banner)
              if (activePendingDoc == null)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.04),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Send Bus Request to Admin',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Your current GPS coordinates are attached automatically so nearby requests within 1 km are grouped together.',
                        style: TextStyle(fontSize: 12.5, color: Colors.black54, height: 1.35),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _locationCtrl,
                        decoration: InputDecoration(
                          labelText: 'Pickup Landmark / Area (optional)',
                          hintText: 'e.g. Sholinganallur Signal, Main Gate',
                          filled: true,
                          fillColor: const Color(0xFFF2F2F7),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _noteCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: 'Additional Note (optional)',
                          hintText: 'e.g. Extra students waiting after evening lab',
                          filled: true,
                          fillColor: const Color(0xFFF2F2F7),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: (_isSubmitting || _isLocating) ? null : () => _submitBusRequest(allDocs),
                          icon: _isSubmitting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : const Icon(Icons.directions_bus_rounded),
                          label: Text(
                            _isSubmitting ? 'Sending Request...' : 'Request Bus',
                            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF007AFF),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 15),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: const Color(0xFF007AFF).withValues(alpha: 0.35), width: 1.4),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF9500).withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Text(
                              'ACTIVE REQUEST · PENDING',
                              style: TextStyle(
                                color: Color(0xFFB25000),
                                fontWeight: FontWeight.w800,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => _cancelPendingRequest(activePendingDoc.id),
                            child: const Text('Withdraw', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Location: ${activeData?['locationLabel'] ?? 'Current GPS'}',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        thresholdReached
                            ? '20+ students are in your 1 km group! Waiting for Admin response.'
                            : 'Your request is live in the Admin 1 km group ($nearbyCount / $_allocationThreshold requests).',
                        style: const TextStyle(fontSize: 13, color: Colors.black54, height: 1.35),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 22),
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  'MY BUS REQUESTS & ADMIN UPDATES',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                    color: Colors.black54,
                  ),
                ),
              ),

              if (snapshot.connectionState == ConnectionState.waiting)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator(color: Colors.black)),
                )
              else if (myDocs.isEmpty)
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Column(
                    children: [
                      Icon(Icons.directions_bus_filled_rounded, size: 42, color: Colors.black26),
                      SizedBox(height: 10),
                      Text('No Bus Requests Yet', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5)),
                      SizedBox(height: 4),
                      Text(
                        'Tap "Request Bus" above to send your live GPS location to Admin.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: Colors.black54),
                      ),
                    ],
                  ),
                )
              else
                ...myDocs.map((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final status = data['status']?.toString() ?? 'Pending';
                  final busNo = data['allocatedBusNumber']?.toString().trim() ?? '';
                  final adminMessage = data['adminMessage']?.toString().trim() ?? '';
                  final locationLabel = data['locationLabel']?.toString() ?? '';
                  final note = data['note']?.toString().trim() ?? '';

                  final Color accent;
                  final IconData icon;
                  final String statusText;
                  final String defaultMessage;

                  if (status == 'Allocated') {
                    accent = const Color(0xFF34C759);
                    icon = Icons.check_circle_rounded;
                    statusText = 'Bus Allocated';
                    defaultMessage = 'Bus allocated! Wait, it will reach you soon.';
                  } else if (status == 'Not Possible') {
                    accent = const Color(0xFFFF3B30);
                    icon = Icons.cancel_rounded;
                    statusText = 'Allocation Not Possible';
                    defaultMessage = 'Bus allocation is not possible. Please manage with your own ways.';
                  } else {
                    accent = const Color(0xFFFF9500);
                    icon = Icons.hourglass_top_rounded;
                    statusText = 'Pending';
                    defaultMessage = 'Sent to Admin. Grouped with nearby students within 1 km.';
                  }

                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: accent.withValues(alpha: 0.35), width: 1.2),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(icon, color: accent, size: 20),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                statusText,
                                style: TextStyle(color: accent, fontWeight: FontWeight.w800, fontSize: 12),
                              ),
                            ),
                            if (busNo.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF007AFF).withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Bus $busNo',
                                  style: const TextStyle(
                                    color: Color(0xFF007AFF),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                            const Spacer(),
                            Text(
                              formatFirestoreTimestamp(data['createdAt']),
                              style: const TextStyle(fontSize: 11.5, color: Colors.black45),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          locationLabel.isNotEmpty ? locationLabel : 'GPS Location',
                          style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                        ),
                        if (note.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(note, style: const TextStyle(fontSize: 13, color: Colors.black54)),
                        ],
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            adminMessage.isNotEmpty ? adminMessage : defaultMessage,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: status == 'Pending' ? Colors.black87 : accent,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          );
        },
      ),
    );
  }
}
