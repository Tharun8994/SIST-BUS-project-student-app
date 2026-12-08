import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/image_base64_helper.dart';

class DriverUpdatesList extends StatelessWidget {
  final String? currentBusNumber;
  final bool darkTheme;
  final bool shrinkWrap;

  const DriverUpdatesList({
    super.key,
    this.currentBusNumber,
    this.darkTheme = false,
    this.shrinkWrap = true,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('driver_notifications')
          .orderBy('createdAt', descending: true)
          .limit(25)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        if (snapshot.hasError) {
          return Text(
            'Could not load driver updates: ${snapshot.error}',
            style: TextStyle(color: darkTheme ? Colors.white70 : Colors.black54, fontSize: 12.5),
          );
        }

        final docs = (snapshot.data?.docs ?? []).where((d) {
          final data = d.data() as Map<String, dynamic>;
          final target = data['targetBusNumber']?.toString().trim().toLowerCase() ?? '';
          if (target.isEmpty || currentBusNumber == null || currentBusNumber!.trim().isEmpty) {
            return true;
          }
          return target == currentBusNumber!.trim().toLowerCase();
        }).toList();

        if (docs.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: darkTheme ? const Color(0xFF141821) : Colors.black.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: Row(
              children: [
                Icon(Icons.notifications_none_rounded,
                    color: Colors.white.withValues(alpha: 0.55), size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'No Admin broadcasts for drivers yet.',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 12.5),
                  ),
                ),
              ],
            ),
          );
        }

        return ListView.separated(
          shrinkWrap: shrinkWrap,
          physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
          itemCount: docs.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final data = docs[index].data() as Map<String, dynamic>;
            final title = data['title']?.toString() ?? 'Admin Update';
            final message = data['message']?.toString() ?? '';
            final priority = data['priority']?.toString() ?? 'Normal';
            final targetBus = data['targetBusNumber']?.toString().trim() ?? '';
            final imageBase64 = data['imageBase64']?.toString().trim() ?? '';
            final imageUrl = data['imageUrl']?.toString().trim() ?? '';

            final accent = priority == 'Urgent'
                ? const Color(0xFFFF453A)
                : (priority == 'Important' ? const Color(0xFFFF9F0A) : const Color(0xFF5AC8FA));

            return Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: darkTheme ? const Color(0xFF141821) : Colors.black.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: accent.withValues(alpha: 0.35), width: 1.1),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          priority,
                          style: TextStyle(color: accent, fontWeight: FontWeight.w800, fontSize: 11),
                        ),
                      ),
                      if (targetBus.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '🚌 $targetBus',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 11),
                          ),
                        ),
                      ],
                      const Spacer(),
                      Text(
                        formatFirestoreTimestamp(data['createdAt']),
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    title,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14.5),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 12.8,
                      height: 1.4,
                    ),
                  ),
                  if (imageBase64.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    GestureDetector(
                      onTap: () => showBase64ImagePreview(
                        context,
                        base64Str: imageBase64,
                        title: title,
                      ),
                      child: buildBase64Photo(
                        imageBase64,
                        height: 165,
                        width: double.infinity,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ] else if (imageUrl.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.network(
                        imageUrl,
                        height: 165,
                        width: double.infinity,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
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
}

void showDriverUpdatesSheet(BuildContext context, {String? currentBusNumber}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.78),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      decoration: const BoxDecoration(
        color: Color(0xFF0B0E14),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(Icons.campaign_rounded, color: Color(0xFF5AC8FA), size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Admin Driver Updates',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.close_rounded, color: Colors.white70),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Flexible(
            child: SingleChildScrollView(
              child: DriverUpdatesList(
                currentBusNumber: currentBusNumber,
                darkTheme: true,
                shrinkWrap: true,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
