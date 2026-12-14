import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:url_launcher/url_launcher.dart';
import '../utils/document_viewer.dart';
import '../screens/campus_navigator_view.dart';
import '../widgets/bus_occupancy_sheet.dart';

class RoutesAndSafetyTab extends StatefulWidget {
  const RoutesAndSafetyTab({super.key});

  @override
  State<RoutesAndSafetyTab> createState() => _RoutesAndSafetyTabState();
}

class _RoutesAndSafetyTabState extends State<RoutesAndSafetyTab> {
  int _selectedSection = 0; // 0 = Campus 3D, 1 = Bus Routes, 2 = Safety Measures
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF2F2F7),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                _selectedSection == 0 ? 8 : 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Navigator & Safety',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: Colors.black,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Row(
                      children: [
                        _buildSegment('Campus', Icons.map_outlined, 0),
                        _buildSegment('Bus Routes', Icons.directions_bus_rounded, 1),
                        _buildSegment('Safety', Icons.shield_rounded, 2),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _selectedSection,
                children: [
                  const CampusNavigatorView(),
                  _buildBusRoutesSection(),
                  _buildSafetyList(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSegment(String label, IconData icon, int index) {
    final selected = _selectedSection == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedSection = index),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
          decoration: BoxDecoration(
            color: selected ? Colors.black : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: selected ? Colors.white : Colors.black54),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : Colors.black54,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBusRoutesSection() {
    return Column(
      children: [
        // Search bar for areas, stops, route title, bus no, or driver
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search area, stop, route, bus no., or driver...',
                hintStyle: const TextStyle(color: Colors.black38, fontSize: 13.5),
                prefixIcon: const Icon(Icons.search_rounded, color: Colors.black54),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _searchQuery = '');
                        },
                        icon: const Icon(Icons.close_rounded, color: Colors.black45),
                      )
                    : null,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              ),
            ),
          ),
        ),

        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('bus_routes')
                .orderBy('createdAt', descending: true)
                .snapshots(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator(color: Colors.black));
              }
              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('Could not load routes: ${snapshot.error}', textAlign: TextAlign.center),
                  ),
                );
              }

              final allDocs = snapshot.data?.docs ?? [];
              if (allDocs.isEmpty) {
                return _buildEmptyState(
                  Icons.directions_bus_rounded,
                  'No Bus Routes Yet',
                  'Bus numbers, drivers, and route stops added from the admin page will appear here.',
                );
              }

              final filteredDocs = allDocs.where((doc) {
                if (_searchQuery.isEmpty) return true;
                final data = doc.data() as Map<String, dynamic>;
                final fields = [
                  data['busNumber'],
                  data['routeTitle'],
                  data['routeStops'],
                  data['driverName'],
                  data['driverPhone'],
                  data['timing'],
                ];
                return fields.any(
                  (f) => f != null && f.toString().toLowerCase().contains(_searchQuery),
                );
              }).toList();

              if (filteredDocs.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.search_off_rounded, size: 48, color: Colors.black26),
                        const SizedBox(height: 12),
                        const Text(
                          'No Matching Routes Found',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'No bus routes or stops matched "$_searchQuery".',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.black54, fontSize: 13.5),
                        ),
                        const SizedBox(height: 14),
                        ElevatedButton(
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.black,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('Show All Routes'),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 120),
                itemCount: filteredDocs.length + 1,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: Row(
                        children: [
                          Text(
                            _searchQuery.isEmpty
                                ? '${filteredDocs.length} Bus Route${filteredDocs.length == 1 ? '' : 's'}'
                                : '${filteredDocs.length} matching route${filteredDocs.length == 1 ? '' : 's'}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: Colors.black54,
                              letterSpacing: 0.4,
                            ),
                          ),
                          const Spacer(),
                          const Text(
                            'Tap any route for full view',
                            style: TextStyle(fontSize: 11.5, color: Colors.black45, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    );
                  }

                  final data = filteredDocs[index - 1].data() as Map<String, dynamic>;
                  final busNumber = data['busNumber']?.toString() ?? 'Bus';
                  final routeTitle = data['routeTitle']?.toString() ?? '';
                  final driverName = data['driverName']?.toString() ?? 'N/A';
                  final driverPhone = data['driverPhone']?.toString() ?? '';
                  final timing = data['timing']?.toString() ?? '';
                  final routeStops = data['routeStops']?.toString() ?? '';

                  return InkWell(
                    onTap: () => _openBigRouteView(context, data),
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF007AFF).withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '🚌 $busNumber',
                                  style: const TextStyle(
                                    color: Color(0xFF007AFF),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                              if (timing.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF2F2F7),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    timing,
                                    style: const TextStyle(
                                      color: Colors.black54,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                              const Spacer(),
                              const Icon(Icons.open_in_full_rounded, size: 16, color: Colors.black38),
                            ],
                          ),
                          if (routeTitle.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              routeTitle,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Colors.black),
                            ),
                          ],
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              const Icon(Icons.person_rounded, size: 15, color: Colors.black54),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  driverPhone.isNotEmpty ? '$driverName · $driverPhone' : driverName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black87),
                                ),
                              ),
                            ],
                          ),
                          if (routeStops.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF7F8FA),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                routeStops,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5, color: Colors.black54, height: 1.35),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  void _openBigRouteView(BuildContext context, Map<String, dynamic> data) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _BigRouteDetailScreen(
          routeData: data,
          highlightQuery: _searchQuery,
        ),
      ),
    );
  }

  Widget _buildSafetyList() {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('safety_measures')
          .orderBy('createdAt', descending: true)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator(color: Colors.black));
        }
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Could not load safety measures: ${snapshot.error}', textAlign: TextAlign.center),
            ),
          );
        }

        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return _buildEmptyState(
            Icons.verified_user_rounded,
            'No Safety Guidelines Yet',
            'Safety instructions, images, and PDFs shared by admin will appear here.',
          );
        }

        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 120),
          itemCount: docs.length,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            final data = docs[index].data() as Map<String, dynamic>;
            final title = data['title']?.toString() ?? 'Safety Notice';
            final category = data['category']?.toString() ?? 'General';
            final priority = data['priority']?.toString() ?? 'Normal';
            final instructions = data['instructions']?.toString() ?? '';
            final imageUrl = data['imageUrl']?.toString() ?? '';
            final imageBase64 = data['imageBase64']?.toString() ?? '';
            final pdfUrl = data['pdfUrl']?.toString() ?? '';
            final pdfBase64 = data['pdfBase64']?.toString() ?? '';
            final hasPdf = pdfUrl.isNotEmpty || pdfBase64.isNotEmpty;

            final priorityColor = priority == 'Urgent'
                ? Colors.redAccent
                : (priority == 'Important' ? Colors.orange : Colors.blueAccent);

            return Container(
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: priorityColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          priority,
                          style: TextStyle(color: priorityColor, fontWeight: FontWeight.w800, fontSize: 12),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          category,
                          style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.w600, fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    title,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.black87),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    instructions,
                    style: const TextStyle(fontSize: 14, color: Colors.black87, height: 1.45),
                  ),
                  if (imageUrl.isNotEmpty || imageBase64.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    buildAttachedImage(imageUrl: imageUrl, imageBase64: imageBase64),
                  ],
                  if (hasPdf) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => openAttachedPdf(
                          context: context,
                          pdfUrl: pdfUrl,
                          pdfBase64: pdfBase64,
                          fileName: data['fileName']?.toString(),
                        ),
                        icon: const Icon(Icons.picture_as_pdf_rounded, color: Colors.redAccent, size: 18),
                        label: const Text('Open Instructions PDF'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.black87,
                          side: BorderSide(color: Colors.grey.shade300),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildEmptyState(IconData icon, String title, String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 52, color: Colors.black26),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.black54, fontSize: 13.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _BigRouteDetailScreen extends StatelessWidget {
  final Map<String, dynamic> routeData;
  final String highlightQuery;

  const _BigRouteDetailScreen({
    required this.routeData,
    this.highlightQuery = '',
  });

  List<String> _parseStops(String raw) {
    if (raw.trim().isEmpty) return [];
    final split = raw
        .split(RegExp(r'[\n,>|•]+|->|—'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return split.isNotEmpty ? split : [raw.trim()];
  }

  Future<void> _callDriver(BuildContext context, String phone) async {
    final cleaned = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.isEmpty) return;
    final uri = Uri(scheme: 'tel', path: cleaned);
    try {
      await launchUrl(uri);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Driver phone: $phone')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busNumber = routeData['busNumber']?.toString() ?? 'Bus';
    final routeTitle = routeData['routeTitle']?.toString() ?? 'Bus Route';
    final driverName = routeData['driverName']?.toString() ?? 'Driver';
    final driverPhone = routeData['driverPhone']?.toString() ?? '';
    final timing = routeData['timing']?.toString() ?? '';
    final routeStopsRaw = routeData['routeStops']?.toString() ?? '';
    final stops = _parseStops(routeStopsRaw);

    return Scaffold(
      backgroundColor: const Color(0xFFF2F2F7),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF2F2F7),
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.black),
        title: Text(
          'Bus $busNumber Details',
          style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 18.5),
        ),
      ),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('live_buses')
            .where('isLive', isEqualTo: true)
            .snapshots(),
        builder: (context, liveSnap) {
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          Map<String, dynamic>? liveByod;
          for (final d in liveSnap.data?.docs ?? []) {
            final item = d.data() as Map<String, dynamic>;
            final itemBus = item['busNumber']?.toString().trim().toLowerCase() ?? '';
            final pingMs = (item['lastPingMs'] as num?)?.toInt() ?? 0;
            if (itemBus == busNumber.trim().toLowerCase() && (nowMs - pingMs) <= 60000) {
              liveByod = item;
              break;
            }
          }

          final effectiveDriverName =
              liveByod?['driverName']?.toString().trim().isNotEmpty == true
                  ? liveByod!['driverName'].toString()
                  : driverName;
          final effectiveDriverPhone =
              liveByod?['driverPhone']?.toString().trim().isNotEmpty == true
                  ? liveByod!['driverPhone'].toString()
                  : driverPhone;
          final liveDriverAge = liveByod?['driverAge']?.toString() ?? '';
          final liveSpeed = (liveByod?['speed'] as num?)?.toDouble();

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              // Hero Route Header Card
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF111827), Color(0xFF1E293B)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF007AFF).withValues(alpha: 0.28),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '🚌 $busNumber',
                            style: const TextStyle(
                              color: Color(0xFF60A5FA),
                              fontWeight: FontWeight.w900,
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (liveByod != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFF34C759).withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'LIVE · ${liveSpeed?.toStringAsFixed(0) ?? '0'} km/h',
                              style: const TextStyle(
                                color: Color(0xFF4ADE80),
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      routeTitle,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        height: 1.25,
                      ),
                    ),
                    if (timing.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const Icon(Icons.schedule_rounded, color: Colors.white70, size: 17),
                          const SizedBox(width: 6),
                          Text(
                            timing,
                            style: const TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Live AI Seat Occupancy & Captured Bus Photo Button
              BusOccupancyButton(busNumber: busNumber),

              const SizedBox(height: 14),

              // Driver Profile Card (Big View)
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
                    Text(
                      liveByod != null ? 'LIVE ONBOARD DRIVER PROFILE' : 'ASSIGNED DRIVER DETAILS',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: Colors.black54,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Container(
                          width: 54,
                          height: 54,
                          decoration: BoxDecoration(
                            color: const Color(0xFF007AFF).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            effectiveDriverName.isNotEmpty ? effectiveDriverName[0].toUpperCase() : 'D',
                            style: const TextStyle(
                              color: Color(0xFF007AFF),
                              fontWeight: FontWeight.w900,
                              fontSize: 22,
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                effectiveDriverName,
                                style: const TextStyle(fontSize: 17.5, fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                [
                                  if (effectiveDriverPhone.isNotEmpty) '📞 $effectiveDriverPhone',
                                  if (liveDriverAge.isNotEmpty) 'Age $liveDriverAge',
                                ].join(' · '),
                                style: const TextStyle(fontSize: 13.5, color: Colors.black54, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (effectiveDriverPhone.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () => _callDriver(context, effectiveDriverPhone),
                          icon: const Icon(Icons.call_rounded, size: 18),
                          label: Text(
                            'Call Driver ($effectiveDriverPhone)',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF34C759),
                            foregroundColor: Colors.white,
                            elevation: 0,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Route Stops / Areas Timeline (Big View)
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
                    Row(
                      children: [
                        const Text(
                          'AREAS & ROUTE STOPS',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                            color: Colors.black54,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${stops.length} Stop${stops.length == 1 ? '' : 's'}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF007AFF),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (stops.isEmpty)
                      const Text(
                        'No stops listed for this route.',
                        style: TextStyle(color: Colors.black54),
                      )
                    else
                      ...List.generate(stops.length, (i) {
                        final stop = stops[i];
                        final isMatch = highlightQuery.isNotEmpty &&
                            stop.toLowerCase().contains(highlightQuery);
                        final isLast = i == stops.length - 1;

                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Column(
                              children: [
                                Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: isMatch
                                        ? const Color(0xFFFF9500)
                                        : (i == 0 || isLast ? Colors.black : const Color(0xFF007AFF)),
                                    shape: BoxShape.circle,
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    '${i + 1}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                if (!isLast)
                                  Container(
                                    width: 2,
                                    height: 22,
                                    color: Colors.grey.shade300,
                                  ),
                              ],
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 10),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: isMatch
                                      ? const Color(0xFFFF9500).withValues(alpha: 0.12)
                                      : const Color(0xFFF7F8FA),
                                  borderRadius: BorderRadius.circular(12),
                                  border: isMatch
                                      ? Border.all(color: const Color(0xFFFF9500).withValues(alpha: 0.5))
                                      : null,
                                ),
                                child: Text(
                                  stop,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: isMatch ? FontWeight.w800 : FontWeight.w600,
                                    color: Colors.black87,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      }),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
