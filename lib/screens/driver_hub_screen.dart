import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/driver_history_helper.dart';
import '../widgets/driver_updates_list.dart';
import 'driver_qr_scanner_screen.dart';
import 'driver_transmitter_screen.dart';
import 'login_screen.dart';

class DriverHubScreen extends StatefulWidget {
  final Map<String, dynamic> driverProfile;

  const DriverHubScreen({
    super.key,
    required this.driverProfile,
  });

  @override
  State<DriverHubScreen> createState() => _DriverHubScreenState();
}

class _DriverHubScreenState extends State<DriverHubScreen> {
  late Map<String, dynamic> _driverProfile;
  List<Map<String, dynamic>> _history = [];
  bool _isLoadingHistory = true;
  bool _isLaunchingBus = false;

  @override
  void initState() {
    super.initState();
    _driverProfile = Map<String, dynamic>.from(widget.driverProfile);
    _markDriverMode();
    _loadHistory();
  }

  Future<void> _markDriverMode() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('last_active_mode', 'driver');
  }

  Future<void> _loadHistory() async {
    final items = await loadDriverBusHistory();
    if (!mounted) return;
    setState(() {
      _history = items;
      _isLoadingHistory = false;
    });
  }

  Future<void> _editProfileDialog() async {
    final nameCtrl = TextEditingController(text: _driverProfile['name']?.toString() ?? '');
    final phoneCtrl = TextEditingController(text: _driverProfile['phone']?.toString() ?? '');
    final ageCtrl = TextEditingController(text: _driverProfile['age']?.toString() ?? '');

    final updated = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141821),
        title: const Text('Edit Driver Profile', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                labelText: 'Driver Name',
                labelStyle: TextStyle(color: Colors.white70),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: phoneCtrl,
              keyboardType: TextInputType.phone,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                labelText: 'Phone Number',
                labelStyle: TextStyle(color: Colors.white70),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ageCtrl,
              keyboardType: TextInputType.number,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                labelText: 'Age',
                labelStyle: TextStyle(color: Colors.white70),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              final phone = phoneCtrl.text.trim();
              final age = int.tryParse(ageCtrl.text.trim());
              if (name.isEmpty || phone.length < 7 || age == null || age < 18 || age > 100) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Enter valid name, phone, and age (18-100).')),
                );
                return;
              }
              Navigator.of(ctx).pop({'name': name, 'phone': phone, 'age': age});
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (updated == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('driver_profile', jsonEncode(updated));
    if (!mounted) return;
    setState(() => _driverProfile = updated);
  }

  Future<void> _reuseHistoryBus(Map<String, dynamic> item) async {
    if (_isLaunchingBus) return;
    setState(() => _isLaunchingBus = true);

    try {
      String busNumber = item['busNumber']?.toString().trim() ?? '';
      String routeTitle = item['routeTitle']?.toString().trim() ?? '';
      String vehicleNumber = item['vehicleNumber']?.toString().trim() ?? '';
      String timing = item['timing']?.toString().trim() ?? '';
      final passId = item['passId']?.toString().trim() ?? '';
      final passCode = item['passCode']?.toString().trim() ?? '';

      if (passId.isNotEmpty) {
        final passRef = FirebaseFirestore.instance.collection('driver_qr_passes').doc(passId);
        final snap = await passRef.get();
        if (snap.exists) {
          final cloudData = snap.data() ?? {};
          if (cloudData['isActive'] == false) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('This Bus QR Pass was deactivated by Admin. Please scan a new QR.'),
                ),
              );
            }
            return;
          }
          busNumber = cloudData['busNumber']?.toString().trim().isNotEmpty == true
              ? cloudData['busNumber'].toString().trim()
              : busNumber;
          routeTitle = cloudData['routeTitle']?.toString().trim() ?? routeTitle;
          vehicleNumber = cloudData['vehicleNumber']?.toString().trim() ?? vehicleNumber;
          timing = cloudData['timing']?.toString().trim() ?? timing;

          final driverAge = _driverProfile['age'] is int
              ? _driverProfile['age'] as int
              : (int.tryParse(_driverProfile['age']?.toString() ?? '') ?? 25);

          await passRef.update({
            'assignedDriverName': _driverProfile['name']?.toString() ?? '',
            'assignedDriverPhone': _driverProfile['phone']?.toString() ?? '',
            'assignedDriverAge': driverAge,
            'lastScannedAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      final assignment = <String, dynamic>{
        'busId': item['busId']?.toString().isNotEmpty == true
            ? item['busId'].toString()
            : (passId.isNotEmpty ? passId : busNumber),
        'passId': passId,
        'passCode': passCode,
        'busNumber': busNumber,
        'routeTitle': routeTitle,
        'vehicleNumber': vehicleNumber,
        'timing': timing,
      };
      await recordDriverBusUsage(assignment);

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DriverTransmitterScreen(
            driverProfile: _driverProfile,
            busAssignment: assignment,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start bus transmitter: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLaunchingBus = false);
    }
  }

  Future<void> _backToLogin() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('last_active_mode', 'login');
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen(initialDriverMode: true)),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = _driverProfile['name']?.toString() ?? 'Driver';
    final phone = _driverProfile['phone']?.toString() ?? '';
    final age = _driverProfile['age']?.toString() ?? '';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backToLogin();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0E14),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0B0E14),
          elevation: 0,
          leading: IconButton(
            tooltip: 'Back to Login',
            onPressed: _backToLogin,
            icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 19),
          ),
          title: const Text(
            'Driver Console',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 18),
          ),
          actions: [
            IconButton(
              tooltip: 'Edit Profile',
              onPressed: _editProfileDialog,
              icon: const Icon(Icons.edit_outlined, color: Colors.white70, size: 20),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
          children: [
            // Driver Profile + Scan QR Card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFF141821),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: const Color(0xFF007AFF).withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(15),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          name.isNotEmpty ? name[0].toUpperCase() : 'D',
                          style: const TextStyle(
                            color: Color(0xFF5AC8FA),
                            fontWeight: FontWeight.w900,
                            fontSize: 20,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '📞 $phone · Age $age',
                              style: const TextStyle(color: Colors.white60, fontSize: 12.5),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => DriverQrScannerScreen(driverProfile: _driverProfile),
                          ),
                        );
                      },
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 21),
                      label: const Text(
                        'SCAN BUS QR TO START GPS',
                        style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5, letterSpacing: 0.6),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF007AFF),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 22),

            // Previous Buses / Trip History
            const Row(
              children: [
                Icon(Icons.history_rounded, color: Colors.white70, size: 17),
                SizedBox(width: 7),
                Text(
                  'PREVIOUS BUSES (TAP TO TRANSMIT)',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),

            if (_isLoadingHistory)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (_history.isEmpty)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF141821),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white10),
                ),
                child: const Text(
                  'No previous buses yet. Scan a Bus QR above — your bus will be saved here so you can start transmitting with one tap next time.',
                  style: TextStyle(color: Colors.white60, fontSize: 12.5, height: 1.4),
                ),
              )
            else
              ..._history.map((item) {
                final bNum = item['busNumber']?.toString() ?? 'BUS';
                final rTitle = item['routeTitle']?.toString() ?? '';
                final vPlate = item['vehicleNumber']?.toString() ?? '';
                final lastMs = (item['lastUsedMs'] as num?)?.toInt() ?? 0;
                final distM = (item['distanceMeters'] as num?)?.toDouble() ?? 0.0;
                final distText = distM >= 1000
                    ? '${(distM / 1000).toStringAsFixed(1)} km'
                    : (distM > 0 ? '${distM.toStringAsFixed(0)} m' : '');
                final metaParts = [
                  if (rTitle.isNotEmpty) rTitle,
                  if (vPlate.isNotEmpty) vPlate,
                  if (distText.isNotEmpty) distText,
                  formatRelativeMs(lastMs),
                ];

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141821),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: _isLaunchingBus ? null : () => _reuseHistoryBus(item),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: const Color(0xFF34C759).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              bNum,
                              style: const TextStyle(
                                color: Color(0xFF34C759),
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              metaParts.join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Remove',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            onPressed: () async {
                              final updated = await removeDriverBusHistoryItem(
                                item['busId']?.toString() ?? '',
                              );
                              if (mounted) setState(() => _history = updated);
                            },
                            icon: const Icon(Icons.close_rounded, color: Colors.white38, size: 17),
                          ),
                          const SizedBox(width: 2),
                          const Icon(Icons.play_circle_fill_rounded, color: Color(0xFF34C759), size: 26),
                        ],
                      ),
                    ),
                  ),
                );
              }),

            const SizedBox(height: 22),

            // Admin Driver Broadcasts & Notifications
            const Row(
              children: [
                Icon(Icons.campaign_rounded, color: Color(0xFF5AC8FA), size: 18),
                SizedBox(width: 7),
                Text(
                  'ADMIN BROADCASTS & UPDATES',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const DriverUpdatesList(
              darkTheme: true,
              shrinkWrap: true,
            ),
          ],
        ),
      ),
    );
  }
}
