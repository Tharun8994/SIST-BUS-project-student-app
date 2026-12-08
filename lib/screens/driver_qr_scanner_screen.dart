import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/driver_history_helper.dart';
import 'driver_transmitter_screen.dart';

class DriverQrScannerScreen extends StatefulWidget {
  final Map<String, dynamic> driverProfile;

  const DriverQrScannerScreen({
    super.key,
    required this.driverProfile,
  });

  @override
  State<DriverQrScannerScreen> createState() => _DriverQrScannerScreenState();
}

class _DriverQrScannerScreenState extends State<DriverQrScannerScreen> {
  final MobileScannerController _scannerController = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool _isProcessing = false;
  String _statusMessage = 'Scan Admin Bus QR Code';

  @override
  void dispose() {
    _scannerController.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_isProcessing) return;
    final barcodes = capture.barcodes;
    if (barcodes.isEmpty || barcodes.first.rawValue == null) return;

    setState(() {
      _isProcessing = true;
      _statusMessage = 'Verifying Bus QR Pass...';
    });
    await _scannerController.stop();

    final raw = barcodes.first.rawValue!.trim();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['app'] != 'SISTCAP_BYOD' ||
          (decoded['busNumber']?.toString().trim() ?? '').isEmpty) {
        _showError('Invalid Bus QR Code.\nPlease scan the Bus QR generated in the SISTCAP Admin Console.');
        return;
      }

      final passId = decoded['passId']?.toString().trim() ?? '';
      String busNumber = decoded['busNumber'].toString().trim();
      String routeTitle = decoded['routeTitle']?.toString().trim() ?? '';
      String vehicleNumber = decoded['vehicleNumber']?.toString().trim() ?? '';
      String timing = decoded['timing']?.toString().trim() ?? '';
      final passCode = decoded['passCode']?.toString().trim() ?? '';

      // Verify against Cloud Firestore if passId is present and attach driver profile
      if (passId.isNotEmpty) {
        final passRef = FirebaseFirestore.instance.collection('driver_qr_passes').doc(passId);
        final snap = await passRef.get();
        if (snap.exists) {
          final cloudData = snap.data() ?? {};
          if (cloudData['isActive'] == false) {
            _showError('This Bus QR Pass was deactivated by Admin.\nPlease request a new QR code.');
            return;
          }
          busNumber = cloudData['busNumber']?.toString().trim().isNotEmpty == true
              ? cloudData['busNumber'].toString().trim()
              : busNumber;
          routeTitle = cloudData['routeTitle']?.toString().trim() ?? routeTitle;
          vehicleNumber = cloudData['vehicleNumber']?.toString().trim() ?? vehicleNumber;
          timing = cloudData['timing']?.toString().trim() ?? timing;

          final driverAge = widget.driverProfile['age'] is int
              ? widget.driverProfile['age'] as int
              : (int.tryParse(widget.driverProfile['age']?.toString() ?? '') ?? 25);

          await passRef.update({
            'assignedDriverName': widget.driverProfile['name']?.toString() ?? '',
            'assignedDriverPhone': widget.driverProfile['phone']?.toString() ?? '',
            'assignedDriverAge': driverAge,
            'lastScannedAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      final assignment = <String, dynamic>{
        'busId': passId.isNotEmpty ? passId : busNumber,
        'passId': passId,
        'passCode': passCode,
        'busNumber': busNumber,
        'routeTitle': routeTitle,
        'vehicleNumber': vehicleNumber,
        'timing': timing,
      };

      await recordDriverBusUsage(assignment);

      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => DriverTransmitterScreen(
            driverProfile: widget.driverProfile,
            busAssignment: assignment,
          ),
        ),
        (route) => false,
      );
    } catch (_) {
      _showError('Could not read Bus QR Code.\nMake sure you scan a valid SISTCAP Admin Bus QR.');
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('QR Scan Failed'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              if (mounted) {
                setState(() {
                  _isProcessing = false;
                  _statusMessage = 'Scan Admin Bus QR Code';
                });
                _scannerController.start();
              }
            },
            child: const Text('Try Again'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final driverName = widget.driverProfile['name']?.toString() ?? 'Driver';

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text(
          'Scan Bus QR Code',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _scannerController,
            onDetect: _onDetect,
          ),
          Center(
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFF34C759), width: 3),
                borderRadius: BorderRadius.circular(24),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 36,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _statusMessage,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Driver: $driverName · Point camera at the Admin Bus QR to start live GPS transmission.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
