import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/document_viewer.dart';

class AlertsTab extends StatelessWidget {
  final int lastSeenMs;
  final VoidCallback onMarkAllRead;

  const AlertsTab({
    super.key,
    required this.lastSeenMs,
    required this.onMarkAllRead,
  });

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
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Alerts & Updates',
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: Colors.black,
                    ),
                  ),
                  TextButton(
                    onPressed: onMarkAllRead,
                    child: const Text(
                      'Mark all read',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: StreamBuilder<QuerySnapshot>(
                stream: FirebaseFirestore.instance
                    .collection('user_notifications')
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
                        child: Text('Could not load alerts: ${snapshot.error}', textAlign: TextAlign.center),
                      ),
                    );
                  }

                  final docs = snapshot.data?.docs ?? [];
                  if (docs.isEmpty) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.notifications_none_rounded, size: 52, color: Colors.black26),
                            SizedBox(height: 12),
                            Text('No Alerts Yet', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                            SizedBox(height: 6),
                            Text(
                              'Route PDFs, safety measures, and announcements from admin will show here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.black54, fontSize: 13.5),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 120),
                    itemCount: docs.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final data = docs[index].data() as Map<String, dynamic>;
                      final title = data['title']?.toString() ?? 'Update';
                      final body = data['body']?.toString() ?? '';
                      final type = data['type']?.toString() ?? 'general';
                      final priority = data['priority']?.toString() ?? 'Normal';
                      final hasImage = data['hasImage'] == true;
                      final hasPdf = data['hasPdf'] == true;
                      final createdAt = data['createdAt'] as Timestamp?;
                      final createdMs = createdAt?.millisecondsSinceEpoch ?? 0;
                      final isUnread = createdMs > lastSeenMs;

                      final icon = type == 'bus_route'
                          ? Icons.directions_bus_rounded
                          : type == 'bus_request'
                              ? Icons.hail_rounded
                              : type == 'lost_found'
                                  ? Icons.inventory_2_rounded
                                  : type == 'route_pdf'
                                      ? Icons.picture_as_pdf_rounded
                                      : (type == 'safety_measure' ? Icons.shield_rounded : Icons.campaign_rounded);
                      final accent = priority == 'Urgent'
                          ? Colors.redAccent
                          : (priority == 'Important' ? Colors.orange : Colors.blueAccent);

                      return InkWell(
                        onTap: () {
                          onMarkAllRead();
                          _openNotificationDetail(context, data);
                        },
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(18),
                            border: isUnread ? Border.all(color: accent.withValues(alpha: 0.45), width: 1.2) : null,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.04),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(icon, color: accent, size: 22),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            title,
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                                          ),
                                        ),
                                        if (isUnread)
                                          Container(
                                            width: 8,
                                            height: 8,
                                            margin: const EdgeInsets.only(left: 6),
                                            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      body,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.black54, fontSize: 13.5, height: 1.35),
                                    ),
                                    if (hasImage || hasPdf) ...[
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          if (hasImage) _chip('Image attached', Icons.image_rounded),
                                          if (hasImage && hasPdf) const SizedBox(width: 6),
                                          if (hasPdf) _chip('PDF attached', Icons.picture_as_pdf_rounded),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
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
        ),
      ),
    );
  }

  Widget _chip(String text, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.black54),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.black54)),
        ],
      ),
    );
  }

  void _openNotificationDetail(BuildContext context, Map<String, dynamic> notif) {
    final refCollection = notif['refCollection']?.toString() ?? '';
    final refId = notif['refId']?.toString() ?? '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  notif['title']?.toString() ?? 'Update',
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                if (refCollection.isEmpty || refId.isEmpty)
                  Text(
                    notif['body']?.toString() ?? '',
                    style: const TextStyle(fontSize: 14.5, color: Colors.black87, height: 1.5),
                  )
                else
                  FutureBuilder<DocumentSnapshot>(
                    future: FirebaseFirestore.instance.collection(refCollection).doc(refId).get(),
                    builder: (context, snap) {
                      if (snap.connectionState == ConnectionState.waiting) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: CircularProgressIndicator(color: Colors.black)),
                        );
                      }
                      final docData = snap.data?.data() as Map<String, dynamic>?;
                      if (docData == null) {
                        return Text(
                          notif['body']?.toString() ?? '',
                          style: const TextStyle(fontSize: 14.5, color: Colors.black87, height: 1.5),
                        );
                      }

                      if (refCollection == 'bus_routes') {
                        final busNumber = docData['busNumber']?.toString() ?? '';
                        final routeTitle = docData['routeTitle']?.toString() ?? '';
                        final driverName = docData['driverName']?.toString() ?? '';
                        final driverPhone = docData['driverPhone']?.toString() ?? '';
                        final timing = docData['timing']?.toString() ?? '';
                        final routeStops = docData['routeStops']?.toString() ?? '';

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (busNumber.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: Colors.blueAccent.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  busNumber,
                                  style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.w800, fontSize: 12.5),
                                ),
                              ),
                            if (routeTitle.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(routeTitle, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                            ],
                            if (driverName.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text('Driver: $driverName${driverPhone.isNotEmpty ? ' ($driverPhone)' : ''}',
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.black87)),
                            ],
                            if (timing.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text('Timing: $timing', style: const TextStyle(fontSize: 13.5, color: Colors.black54)),
                            ],
                            if (routeStops.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF2F2F7),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(routeStops, style: const TextStyle(fontSize: 14, height: 1.45, color: Colors.black87)),
                              ),
                            ],
                          ],
                        );
                      }

                      final fullText = docData['instructions']?.toString() ??
                          docData['note']?.toString() ??
                          docData['description']?.toString() ??
                          notif['body']?.toString() ??
                          '';
                      final uploaderName = docData['uploaderName']?.toString() ?? '';
                      final imageUrl = docData['imageUrl']?.toString() ?? '';
                      final imageBase64 = docData['imageBase64']?.toString() ?? '';
                      final pdfUrl = docData['pdfUrl']?.toString() ?? '';
                      final pdfBase64 = docData['pdfBase64']?.toString() ?? '';
                      final hasPdf = pdfUrl.isNotEmpty || pdfBase64.isNotEmpty;

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (uploaderName.isNotEmpty) ...[
                            Text(
                              'Posted by $uploaderName${docData['uploaderRegNo'] != null && docData['uploaderRegNo'].toString().isNotEmpty ? ' · ${docData['uploaderRegNo']}' : ''}',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.blueAccent),
                            ),
                            const SizedBox(height: 6),
                          ],
                          if (fullText.isNotEmpty)
                            Text(
                              fullText,
                              style: const TextStyle(fontSize: 14.5, color: Colors.black87, height: 1.5),
                            ),
                          if (imageUrl.isNotEmpty || imageBase64.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            buildAttachedImage(imageUrl: imageUrl, imageBase64: imageBase64, height: 220),
                          ],
                          if (hasPdf) ...[
                            const SizedBox(height: 16),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: () => openAttachedPdf(
                                  context: context,
                                  pdfUrl: pdfUrl,
                                  pdfBase64: pdfBase64,
                                  fileName: docData['fileName']?.toString(),
                                ),
                                icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                                label: Text('Open ${docData['fileName'] ?? 'PDF'}'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.black,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 14),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
