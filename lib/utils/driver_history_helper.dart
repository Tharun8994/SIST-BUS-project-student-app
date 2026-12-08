import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

const String _driverHistoryKey = 'driver_bus_history';

Future<List<Map<String, dynamic>>> loadDriverBusHistory() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_driverHistoryKey);
  if (raw == null || raw.isEmpty) return [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    }
  } catch (_) {}
  return [];
}

Future<void> recordDriverBusUsage(
  Map<String, dynamic> busAssignment, {
  double? distanceMeters,
  int? durationSec,
  int? pings,
}) async {
  final busNumber = busAssignment['busNumber']?.toString().trim() ?? '';
  if (busNumber.isEmpty) return;

  final busId = (busAssignment['busId'] ?? busAssignment['passId'] ?? busNumber)
      .toString()
      .trim();

  final existing = await loadDriverBusHistory();
  final prev = existing.cast<Map<String, dynamic>?>().firstWhere(
        (e) =>
            (e?['busId']?.toString() ?? '') == busId ||
            (e?['busNumber']?.toString().toLowerCase() ?? '') == busNumber.toLowerCase(),
        orElse: () => null,
      );

  final entry = <String, dynamic>{
    'busId': busId,
    'passId': busAssignment['passId']?.toString() ?? prev?['passId'] ?? '',
    'passCode': busAssignment['passCode']?.toString() ?? prev?['passCode'] ?? '',
    'busNumber': busNumber,
    'routeTitle': busAssignment['routeTitle']?.toString() ?? prev?['routeTitle'] ?? '',
    'vehicleNumber': busAssignment['vehicleNumber']?.toString() ?? prev?['vehicleNumber'] ?? '',
    'timing': busAssignment['timing']?.toString() ?? prev?['timing'] ?? '',
    'lastUsedMs': DateTime.now().millisecondsSinceEpoch,
    'distanceMeters': distanceMeters ?? prev?['distanceMeters'] ?? 0.0,
    'durationSec': durationSec ?? prev?['durationSec'] ?? 0,
    'pings': pings ?? prev?['pings'] ?? 0,
  };

  final filtered = existing.where((e) {
    final eId = e['busId']?.toString() ?? '';
    final eBus = e['busNumber']?.toString().toLowerCase() ?? '';
    return eId != busId && eBus != busNumber.toLowerCase();
  }).toList();

  final updated = [entry, ...filtered].take(15).toList();
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_driverHistoryKey, jsonEncode(updated));
}

Future<List<Map<String, dynamic>>> removeDriverBusHistoryItem(String busId) async {
  final existing = await loadDriverBusHistory();
  final updated = existing.where((e) => (e['busId']?.toString() ?? '') != busId).toList();
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_driverHistoryKey, jsonEncode(updated));
  return updated;
}

String formatRelativeMs(int ms) {
  if (ms <= 0) return 'Recently';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  final diff = DateTime.now().difference(dt);
  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
}
