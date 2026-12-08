import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../screens/lost_and_found_screen.dart';
import '../screens/incident_report_screen.dart';
import '../screens/bus_request_screen.dart';
import '../utils/image_base64_helper.dart';

class SettingsTab extends StatelessWidget {
  static const _settingsChannel = MethodChannel('com.sistcap.bus/settings');

  final Map<String, dynamic> userData;
  final Future<void> Function() onSyncProfile;
  final Future<void> Function() onMarkNotificationsRead;

  const SettingsTab({
    super.key,
    required this.userData,
    required this.onSyncProfile,
    required this.onMarkNotificationsRead,
  });

  Future<void> _signOut(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign Out?'),
        content: const Text('You will need your Register Number and DOB to sign back in.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sign Out', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await FirebaseAuth.instance.signOut();
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (!context.mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/login', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final profile = extractPublicProfileSnapshot(
      userData: userData,
      uid: uid,
      fallbackRole: 'student',
    );
    final name = profile['name'] ?? 'Student';
    final regNo = profile['regNo'] ?? '';
    final photo = profile['photo'] ?? '';
    final dept = profile['department'] ?? '';

    return Scaffold(
      backgroundColor: const Color(0xFFF2F2F7),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 125),
          children: [
            const Text(
              'Settings',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.6,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 16),

            // Profile Card
            InkWell(
              onTap: () => Navigator.of(context).pushNamed('/profile'),
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    ClipOval(
                      child: Container(
                        width: 58,
                        height: 58,
                        color: Colors.grey.shade200,
                        child: photo.isNotEmpty
                            ? Image.network(
                                photo,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => const Icon(Icons.person_rounded, size: 30, color: Colors.grey),
                              )
                            : const Icon(Icons.person_rounded, size: 30, color: Colors.grey),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.black),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            [if (regNo.isNotEmpty) regNo, if (dept.isNotEmpty) dept].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: Colors.black54, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: Colors.black38),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 22),
            const Padding(
              padding: EdgeInsets.only(left: 4, bottom: 8),
              child: Text(
                'CAMPUS SERVICES',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: Colors.black54,
                ),
              ),
            ),

            // 1. Digital Lost & Found
            StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('lost_and_found')
                  .where('status', isEqualTo: 'Available')
                  .snapshots(),
              builder: (context, snap) {
                final availableCount = snap.data?.docs.length ?? 0;
                return _featureCard(
                  icon: Icons.inventory_2_rounded,
                  iconBg: const Color(0xFF007AFF),
                  title: 'Digital Lost & Found',
                  subtitle: 'Upload found items (Base64 photo + pickup note) & view finder profile',
                  badgeText: availableCount > 0 ? '$availableCount Active' : null,
                  badgeColor: const Color(0xFF34C759),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LostAndFoundScreen(userData: userData),
                    ),
                  ),
                );
              },
            ),

            const SizedBox(height: 12),

            // 2. Incident Report & Suggestions
            StreamBuilder<QuerySnapshot>(
              stream: uid.isEmpty
                  ? const Stream.empty()
                  : FirebaseFirestore.instance
                      .collection('incident_reports')
                      .where('reporterUid', isEqualTo: uid)
                      .snapshots(),
              builder: (context, snap) {
                final docs = snap.data?.docs ?? [];
                final repliesCount = docs.where((d) {
                  final reply = (d.data() as Map<String, dynamic>)['adminReply']?.toString().trim() ?? '';
                  return reply.isNotEmpty;
                }).length;
                return _featureCard(
                  icon: Icons.report_problem_rounded,
                  iconBg: const Color(0xFFFF9500),
                  title: 'Incident Report & Suggestions',
                  subtitle: 'Report bus issues with compressed photos & view Admin replies',
                  badgeText: repliesCount > 0
                      ? '$repliesCount ${repliesCount == 1 ? 'Reply' : 'Replies'}'
                      : (docs.isNotEmpty ? '${docs.length} Sent' : null),
                  badgeColor: repliesCount > 0 ? const Color(0xFF007AFF) : Colors.black54,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => IncidentReportScreen(userData: userData),
                    ),
                  ),
                );
              },
            ),

            const SizedBox(height: 12),

            // 3. Bus Request (1 km Location Group)
            StreamBuilder<QuerySnapshot>(
              stream: uid.isEmpty
                  ? const Stream.empty()
                  : FirebaseFirestore.instance
                      .collection('bus_requests')
                      .where('requesterUid', isEqualTo: uid)
                      .snapshots(),
              builder: (context, snap) {
                final docs = (snap.data?.docs ?? []).toList();
                docs.sort((a, b) {
                  final aMs = ((a.data() as Map<String, dynamic>)['createdAt'] as Timestamp?)
                          ?.millisecondsSinceEpoch ??
                      0;
                  final bMs = ((b.data() as Map<String, dynamic>)['createdAt'] as Timestamp?)
                          ?.millisecondsSinceEpoch ??
                      0;
                  return bMs.compareTo(aMs);
                });
                final latestStatus = docs.isNotEmpty
                    ? (docs.first.data() as Map<String, dynamic>)['status']?.toString()
                    : null;
                final badgeText = latestStatus == 'Allocated'
                    ? 'Bus Allocated'
                    : latestStatus == 'Not Possible'
                        ? 'Not Possible'
                        : latestStatus == 'Pending'
                            ? 'Pending'
                            : 'Request Bus';
                final badgeColor = latestStatus == 'Allocated'
                    ? const Color(0xFF34C759)
                    : latestStatus == 'Not Possible'
                        ? const Color(0xFFFF3B30)
                        : latestStatus == 'Pending'
                            ? const Color(0xFFFF9500)
                            : const Color(0xFF5856D6);
                return _featureCard(
                  icon: Icons.directions_bus_filled_rounded,
                  iconBg: const Color(0xFF5856D6),
                  title: 'Bus Request',
                  subtitle: 'Request a bus from your GPS location (grouped within 1 km)',
                  badgeText: badgeText,
                  badgeColor: badgeColor,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BusRequestScreen(userData: userData),
                    ),
                  ),
                );
              },
            ),

            const SizedBox(height: 24),
            const Padding(
              padding: EdgeInsets.only(left: 4, bottom: 8),
              child: Text(
                'DEVICE & ACCOUNT',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: Colors.black54,
                ),
              ),
            ),

            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  _settingsRow(
                    icon: Icons.location_on_rounded,
                    color: Colors.green,
                    title: 'Location Services',
                    onTap: () => _settingsChannel.invokeMethod('openLocationSettings'),
                  ),
                  _rowDivider(),
                  _settingsRow(
                    icon: Icons.admin_panel_settings_rounded,
                    color: Colors.blueAccent,
                    title: 'App Permissions',
                    onTap: () => _settingsChannel.invokeMethod('openAppSettings'),
                  ),
                  _rowDivider(),
                  _settingsRow(
                    icon: Icons.sync_rounded,
                    color: Colors.deepPurpleAccent,
                    title: 'Sync Profile & Mark Alerts Read',
                    onTap: () async {
                      await onSyncProfile();
                      await onMarkNotificationsRead();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Profile synced & notifications updated.')),
                        );
                      }
                    },
                  ),
                  _rowDivider(),
                  _settingsRow(
                    icon: Icons.logout_rounded,
                    color: Colors.redAccent,
                    title: 'Sign Out',
                    titleColor: Colors.redAccent,
                    onTap: () => _signOut(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _featureCard({
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    String? badgeText,
    Color badgeColor = Colors.blueAccent,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: iconBg.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, color: iconBg, size: 25),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: Colors.black),
                        ),
                      ),
                      if (badgeText != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(color: badgeColor, fontSize: 11, fontWeight: FontWeight.w800),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 12.5, color: Colors.black54, height: 1.35),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.chevron_right_rounded, color: Colors.black38),
          ],
        ),
      ),
    );
  }

  Widget _settingsRow({
    required IconData icon,
    required Color color,
    required String title,
    Color titleColor = Colors.black87,
    required VoidCallback onTap,
  }) {
    return ListTile(
      onTap: onTap,
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: color, size: 20),
      ),
      title: Text(
        title,
        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: titleColor),
      ),
      trailing: const Icon(Icons.chevron_right_rounded, color: Colors.black26, size: 20),
    );
  }

  Widget _rowDivider() {
    return Padding(
      padding: const EdgeInsets.only(left: 68),
      child: Divider(height: 1, color: Colors.grey.shade200),
    );
  }
}
