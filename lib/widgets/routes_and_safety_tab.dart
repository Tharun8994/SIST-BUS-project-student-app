import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/document_viewer.dart';

class RoutesAndSafetyTab extends StatefulWidget {
  const RoutesAndSafetyTab({super.key});

  @override
  State<RoutesAndSafetyTab> createState() => _RoutesAndSafetyTabState();
}

class _RoutesAndSafetyTabState extends State<RoutesAndSafetyTab> {
  int _selectedSection = 0; // 0 = Bus Routes, 1 = Safety Measures

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF2F2F7),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Navigator & Safety',
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: Colors.black,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Row(
                      children: [
                        _buildSegment('Bus Routes', Icons.directions_bus_rounded, 0),
                        _buildSegment('Safety Measures', Icons.shield_rounded, 1),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _selectedSection == 0 ? _buildBusRoutesTable() : _buildSafetyList(),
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
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? Colors.black : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: selected ? Colors.white : Colors.black54),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : Colors.black54,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBusRoutesTable() {
    return StreamBuilder<QuerySnapshot>(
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

        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return _buildEmptyState(
            Icons.directions_bus_rounded,
            'No Bus Routes Yet',
            'Bus numbers, drivers, and route stops added from the admin page will appear here.',
          );
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
          child: Container(
            width: double.infinity,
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
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  showCheckboxColumn: false,
                  headingRowColor: WidgetStateProperty.all(const Color(0xFFF8F9FB)),
                  columnSpacing: 20,
                  dataRowMinHeight: 54,
                  dataRowMaxHeight: 74,
                  columns: const [
                    DataColumn(label: Text('Bus No.', style: TextStyle(fontWeight: FontWeight.w800))),
                    DataColumn(label: Text('Route', style: TextStyle(fontWeight: FontWeight.w800))),
                    DataColumn(label: Text('Driver', style: TextStyle(fontWeight: FontWeight.w800))),
                    DataColumn(label: Text('Timing', style: TextStyle(fontWeight: FontWeight.w800))),
                    DataColumn(label: Text('Stops', style: TextStyle(fontWeight: FontWeight.w800))),
                  ],
                  rows: docs.map((doc) {
                    final data = doc.data() as Map<String, dynamic>;
                    final busNumber = data['busNumber']?.toString() ?? 'Bus';
                    final routeTitle = data['routeTitle']?.toString() ?? '';
                    final driverName = data['driverName']?.toString() ?? 'N/A';
                    final timing = data['timing']?.toString() ?? '';
                    final routeStops = data['routeStops']?.toString() ?? '';

                    return DataRow(
                      onSelectChanged: (_) => _showRouteDetails(context, data),
                      cells: [
                        DataCell(
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.blueAccent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              busNumber,
                              style: const TextStyle(
                                color: Colors.blueAccent,
                                fontWeight: FontWeight.w800,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ),
                        DataCell(
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 160),
                            child: Text(
                              routeTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                            ),
                          ),
                        ),
                        DataCell(
                          Text(
                            driverName,
                            style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13.5),
                          ),
                        ),
                        DataCell(
                          Text(
                            timing.isNotEmpty ? timing : '—',
                            style: const TextStyle(color: Colors.black54, fontSize: 13),
                          ),
                        ),
                        DataCell(
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 220),
                            child: Text(
                              routeStops,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.black54, fontSize: 12.5),
                            ),
                          ),
                        ),
                      ],
                    );
                  }).toList(),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showRouteDetails(BuildContext context, Map<String, dynamic> data) {
    final busNumber = data['busNumber']?.toString() ?? 'Bus';
    final routeTitle = data['routeTitle']?.toString() ?? '';
    final driverName = data['driverName']?.toString() ?? '';
    final driverPhone = data['driverPhone']?.toString() ?? '';
    final timing = data['timing']?.toString() ?? '';
    final routeStops = data['routeStops']?.toString() ?? '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.blueAccent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  busNumber,
                  style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.w800, fontSize: 13),
                ),
              ),
              const SizedBox(height: 10),
              Text(routeTitle, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              _detailRow(Icons.person_rounded, 'Driver', driverName),
              if (driverPhone.isNotEmpty) _detailRow(Icons.phone_rounded, 'Contact', driverPhone),
              if (timing.isNotEmpty) _detailRow(Icons.schedule_rounded, 'Timing', timing),
              const SizedBox(height: 12),
              const Text('Route Stops', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.black87)),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F2F7),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(routeStops, style: const TextStyle(fontSize: 14, height: 1.5, color: Colors.black87)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.blueAccent),
          const SizedBox(width: 8),
          Text('$label: ', style: const TextStyle(fontWeight: FontWeight.w600, color: Colors.black54)),
          Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w600, color: Colors.black87))),
        ],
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
            Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Colors.black54, fontSize: 13.5)),
          ],
        ),
      ),
    );
  }
}
