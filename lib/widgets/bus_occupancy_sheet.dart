import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const String _kOccupancyWorkerBase = 'https://sistcap-occupancy.sistcap-bus-ai.workers.dev';

String normalizeBusOccupancyId(String rawBus) {
  final cleaned = rawBus
      .trim()
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9_-]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? 'BUS-01' : cleaned;
}

class BusOccupancyButton extends StatelessWidget {
  final String busNumber;
  final bool compact;

  const BusOccupancyButton({
    super.key,
    required this.busNumber,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: () => showBusOccupancySheet(context, busNumber: busNumber),
        icon: const Icon(Icons.airline_seat_recline_normal_rounded, size: 19),
        label: Text(
          compact ? 'Seat Occupancy' : 'Check Live Seat Occupancy',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF0F172A),
          foregroundColor: Colors.white,
          padding: EdgeInsets.symmetric(vertical: compact ? 11 : 14, horizontal: 16),
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    );
  }
}

Future<void> showBusOccupancySheet(BuildContext context, {required String busNumber}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _BusOccupancyModal(busNumber: busNumber),
  );
}

class _BusOccupancyModal extends StatefulWidget {
  final String busNumber;
  const _BusOccupancyModal({required this.busNumber});

  @override
  State<_BusOccupancyModal> createState() => _BusOccupancyModalState();
}

class _BusOccupancyModalState extends State<_BusOccupancyModal> {
  bool _loading = true;
  bool _capturing = false;
  String? _error;
  Map<String, dynamic>? _data;
  Timer? _pollTimer;
  String? _baselineUpdatedAt;

  @override
  void initState() {
    super.initState();
    _triggerLiveCaptureAndPoll();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<Map<String, dynamic>> _fetchStatus(String id) async {
    final uri = Uri.parse('$_kOccupancyWorkerBase/status?busId=${Uri.encodeComponent(id)}');
    final res = await http.get(uri).timeout(const Duration(seconds: 6));
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}');
    }
    var decoded = jsonDecode(res.body) as Map<String, dynamic>;
    if (decoded['hasData'] != true && id != 'BUS-01') {
      final fallback = await http
          .get(Uri.parse('$_kOccupancyWorkerBase/status?busId=BUS-01'))
          .timeout(const Duration(seconds: 6));
      if (fallback.statusCode == 200) {
        final fbJson = jsonDecode(fallback.body) as Map<String, dynamic>;
        if (fbJson['hasData'] == true) {
          decoded = fbJson;
        }
      }
    }
    return decoded;
  }

  Future<void> _triggerLiveCaptureAndPoll() async {
    _pollTimer?.cancel();
    setState(() {
      _loading = true;
      _capturing = true;
      _error = null;
    });

    final id = normalizeBusOccupancyId(widget.busNumber);
    try {
      // Load previous known reading first so UI never blanks out
      final initial = await _fetchStatus(id);
      _baselineUpdatedAt = initial['updatedAt']?.toString();
      if (!mounted) return;
      setState(() {
        _data = initial;
        _loading = false;
      });

      // Trigger on-demand ESP32-CAM capture via Cloudflare Worker
      await http
          .post(Uri.parse('$_kOccupancyWorkerBase/request-capture?busId=${Uri.encodeComponent(id)}'))
          .timeout(const Duration(seconds: 5));
      if (id != 'BUS-01') {
        await http
            .post(Uri.parse('$_kOccupancyWorkerBase/request-capture?busId=BUS-01'))
            .timeout(const Duration(seconds: 5));
      }

      // Poll every 1.5s up to ~12s waiting for fresh ESP32-CAM analysis
      int attempts = 0;
      _pollTimer = Timer.periodic(const Duration(milliseconds: 1500), (timer) async {
        attempts++;
        if (!mounted || attempts > 8) {
          timer.cancel();
          if (mounted) setState(() => _capturing = false);
          return;
        }
        try {
          final fresh = await _fetchStatus(id);
          final freshTs = fresh['updatedAt']?.toString();
          if (!mounted) return;
          if (fresh['hasData'] == true && freshTs != null && freshTs != _baselineUpdatedAt) {
            timer.cancel();
            setState(() {
              _data = fresh;
              _capturing = false;
            });
          }
        } catch (_) {}
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _capturing = false;
      });
    }
  }

  Color _statusColor(int pct) {
    if (pct <= 0) return const Color(0xFF64748B);
    if (pct <= 45) return const Color(0xFF16A34A);
    if (pct <= 80) return const Color(0xFFF59E0B);
    return const Color(0xFFDC2626);
  }

  String _friendlyStatus(String status, int pct) {
    switch (status) {
      case 'EMPTY':
        return 'Empty — Plenty of Seats';
      case 'LOW':
        return 'Seats Available';
      case 'MEDIUM':
        return 'Filling Up';
      case 'HIGH':
        return 'Crowded — Standing Likely';
      case 'OVERLOADED':
        return 'Bus Full / Over Capacity';
      default:
        return pct > 80 ? 'Crowded' : 'Seats Available';
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _data;
    final hasData = snap?['hasData'] == true;
    final pct = (snap?['occupancyPercent'] as num?)?.toInt() ?? 0;
    final status = snap?['status']?.toString() ?? 'EMPTY';
    final updatedAt = snap?['updatedAt']?.toString() ?? '';
    final accent = _statusColor(pct);

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Bus ${widget.busNumber} · Seat Occupancy',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _capturing
                          ? 'Requesting live capture from onboard bus camera...'
                          : 'Live AI occupancy percentage',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: _capturing ? const Color(0xFF0284C7) : Colors.black54,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (_capturing)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              IconButton(
                onPressed: _triggerLiveCaptureAndPoll,
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Request new occupancy check',
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 36),
              child: Center(child: CircularProgressIndicator(color: Colors.black)),
            )
          else if (_error != null)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                'Unable to check occupancy: $_error',
                style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.w600),
              ),
            )
          else if (!hasData)
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: const Column(
                children: [
                  Icon(Icons.airline_seat_recline_normal_rounded, size: 38, color: Colors.black38),
                  SizedBox(height: 10),
                  Text(
                    'Waiting for Live Bus Reading',
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                  ),
                  SizedBox(height: 6),
                  Text(
                    'A live occupancy request was sent to the onboard ESP32 controller. Percentage appears here automatically once processed.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: Colors.black54, height: 1.4),
                  ),
                ],
              ),
            )
          else
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: accent.withValues(alpha: 0.28)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '$pct%',
                        style: TextStyle(
                          fontSize: 44,
                          fontWeight: FontWeight.w900,
                          color: accent,
                          height: 1,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _friendlyStatus(status, pct),
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                              ),
                              const Text(
                                'Estimated onboard occupancy',
                                style: TextStyle(fontSize: 12.5, color: Colors.black54, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: (pct / 100.0).clamp(0.0, 1.0),
                      minHeight: 11,
                      backgroundColor: Colors.black12,
                      valueColor: AlwaysStoppedAnimation<Color>(accent),
                    ),
                  ),
                  if (updatedAt.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Last checked: $updatedAt',
                      style: const TextStyle(fontSize: 11.5, color: Colors.black54, fontWeight: FontWeight.w600),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
