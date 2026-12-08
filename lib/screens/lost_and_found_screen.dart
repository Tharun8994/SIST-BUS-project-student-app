import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import '../utils/image_base64_helper.dart';

class LostAndFoundScreen extends StatefulWidget {
  final Map<String, dynamic> userData;

  const LostAndFoundScreen({super.key, required this.userData});

  @override
  State<LostAndFoundScreen> createState() => _LostAndFoundScreenState();
}

class _LostAndFoundScreenState extends State<LostAndFoundScreen> {
  String _filter = 'All'; // All, Available, Claimed, My Posts

  String get _currentUid => FirebaseAuth.instance.currentUser?.uid ?? '';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF2F2F7),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF2F2F7),
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.black),
        title: const Text(
          'Digital Lost & Found',
          style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 20),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _openPostModal,
              icon: const Icon(Icons.add_a_photo_rounded, size: 17),
              label: const Text('Post', style: TextStyle(fontWeight: FontWeight.w700)),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: ['All', 'Available', 'Claimed', 'My Posts'].map((label) {
                final selected = _filter == label;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(label),
                    selected: selected,
                    onSelected: (_) => setState(() => _filter = label),
                    selectedColor: Colors.black,
                    backgroundColor: Colors.white,
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : Colors.black87,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: selected ? Colors.black : Colors.grey.shade300),
                    ),
                    showCheckmark: false,
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('lost_and_found')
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
                      child: Text(
                        'Could not load Lost & Found items: ${snapshot.error}',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }

                final allDocs = snapshot.data?.docs ?? [];
                final docs = allDocs.where((doc) {
                  final d = doc.data() as Map<String, dynamic>;
                  final status = d['status']?.toString() ?? 'Available';
                  final uid = d['uploaderUid']?.toString() ?? '';
                  if (_filter == 'Available') return status == 'Available';
                  if (_filter == 'Claimed') return status == 'Claimed';
                  if (_filter == 'My Posts') return uid == _currentUid;
                  return true;
                }).toList();

                if (docs.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.inventory_2_outlined, size: 54, color: Colors.black26),
                          const SizedBox(height: 12),
                          const Text(
                            'No Items Posted Yet',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _filter == 'All'
                                ? 'Found something on a bus or bay? Tap Post to upload a photo and pickup note.'
                                : 'No items match the "$_filter" filter.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.black54, fontSize: 13.5),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                  itemCount: docs.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 14),
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final data = doc.data() as Map<String, dynamic>;
                    return _buildItemCard(doc.id, data);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemCard(String docId, Map<String, dynamic> data) {
    final title = data['title']?.toString() ?? 'Found Item';
    final note = data['note']?.toString() ?? '';
    final busNumber = data['busNumber']?.toString() ?? '';
    final locationFound = data['locationFound']?.toString() ?? '';
    final imageBase64 = data['imageBase64']?.toString() ?? '';
    final status = data['status']?.toString() ?? 'Available';
    final uploaderUid = data['uploaderUid']?.toString() ?? '';
    final uploaderName = data['uploaderName']?.toString() ?? 'Campus User';
    final uploaderRole = data['uploaderRole']?.toString() ?? 'student';
    final uploaderRegNo = data['uploaderRegNo']?.toString() ?? '';
    final uploaderPhoto = data['uploaderPhoto']?.toString() ?? '';
    final isOwner = uploaderUid.isNotEmpty && uploaderUid == _currentUid;
    final isAvailable = status == 'Available';

    return Container(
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
          if (imageBase64.isNotEmpty)
            GestureDetector(
              onTap: () => showBase64ImagePreview(context, base64Str: imageBase64, title: title),
              child: Stack(
                children: [
                  buildBase64Photo(
                    imageBase64,
                    height: 210,
                    width: double.infinity,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                  Positioned(
                    top: 12,
                    left: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: isAvailable ? const Color(0xFF34C759) : Colors.black87,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        status,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 10,
                    right: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.zoom_in_rounded, color: Colors.white, size: 15),
                          SizedBox(width: 4),
                          Text(
                            'Tap to zoom',
                            style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: Colors.black,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatFirestoreTimestamp(data['createdAt']),
                      style: const TextStyle(fontSize: 12, color: Colors.black45, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                if (busNumber.isNotEmpty || locationFound.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (busNumber.isNotEmpty)
                        _metaChip(Icons.directions_bus_rounded, busNumber, Colors.blueAccent),
                      if (locationFound.isNotEmpty)
                        _metaChip(Icons.place_rounded, locationFound, Colors.deepPurpleAccent),
                    ],
                  ),
                ],
                if (note.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF7F7FA),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Text(
                      note,
                      style: const TextStyle(fontSize: 14, color: Colors.black87, height: 1.4),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                InkWell(
                  onTap: () => _showUploaderProfileSheet(data),
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        _buildAvatar(uploaderPhoto, size: 38),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Posted by $uploaderName',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: Colors.black87,
                                ),
                              ),
                              Text(
                                [
                                  uploaderRole.toUpperCase(),
                                  if (uploaderRegNo.isNotEmpty) uploaderRegNo,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.black54,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'View Profile',
                              style: TextStyle(
                                color: Colors.blueAccent,
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                              ),
                            ),
                            Icon(Icons.chevron_right_rounded, color: Colors.blueAccent, size: 18),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if (isOwner) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _toggleClaimed(docId, status),
                          icon: Icon(
                            isAvailable ? Icons.check_circle_outline_rounded : Icons.refresh_rounded,
                            size: 18,
                          ),
                          label: Text(isAvailable ? 'Mark Claimed' : 'Mark Available'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.black87,
                            side: BorderSide(color: Colors.grey.shade300),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      IconButton.outlined(
                        onPressed: () => _deleteItem(docId),
                        icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
                        style: IconButton.styleFrom(
                          side: BorderSide(color: Colors.redAccent.withValues(alpha: 0.3)),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaChip(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatar(String photoUrl, {double size = 44}) {
    return ClipOval(
      child: Container(
        width: size,
        height: size,
        color: Colors.grey.shade200,
        child: photoUrl.isNotEmpty
            ? Image.network(
                photoUrl,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Icon(Icons.person_rounded, size: size * 0.55, color: Colors.grey),
              )
            : Icon(Icons.person_rounded, size: size * 0.55, color: Colors.grey),
      ),
    );
  }

  void _showUploaderProfileSheet(Map<String, dynamic> data) {
    final name = data['uploaderName']?.toString() ?? 'Campus User';
    final role = data['uploaderRole']?.toString() ?? 'student';
    final regNo = data['uploaderRegNo']?.toString() ?? '';
    final department = data['uploaderDepartment']?.toString() ?? '';
    final year = data['uploaderYear']?.toString() ?? '';
    final contact = data['uploaderContact']?.toString() ?? '';
    final photo = data['uploaderPhoto']?.toString() ?? '';

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 18),
              _buildAvatar(photo, size: 78),
              const SizedBox(height: 12),
              Text(
                name,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.blueAccent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  role.toUpperCase(),
                  style: const TextStyle(
                    color: Colors.blueAccent,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F7FA),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    if (regNo.isNotEmpty)
                      _profileRow(Icons.badge_rounded, 'ID / Register No.', regNo),
                    if (department.isNotEmpty)
                      _profileRow(Icons.school_rounded, 'Department', department),
                    if (year.isNotEmpty)
                      _profileRow(Icons.date_range_rounded, 'Year / Batch', year),
                    if (contact.isNotEmpty)
                      _profileRow(Icons.contact_phone_rounded, 'Pickup / Contact', contact),
                    if (regNo.isEmpty && department.isEmpty && year.isEmpty && contact.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Verified campus member',
                          style: TextStyle(color: Colors.black54, fontWeight: FontWeight.w600),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.black,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Close', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _profileRow(IconData icon, String label, String value) {
    return ListTile(
      dense: true,
      leading: Icon(icon, color: Colors.blueAccent, size: 20),
      title: Text(label, style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
      subtitle: Text(
        value,
        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: Colors.black87),
      ),
    );
  }

  Future<void> _toggleClaimed(String docId, String currentStatus) async {
    final nextStatus = currentStatus == 'Available' ? 'Claimed' : 'Available';
    try {
      await FirebaseFirestore.instance.collection('lost_and_found').doc(docId).update({
        'status': nextStatus,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to update: $e')));
      }
    }
  }

  Future<void> _deleteItem(String docId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Item?'),
        content: const Text('This removes the Lost & Found post for all users.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await FirebaseFirestore.instance.collection('lost_and_found').doc(docId).delete();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to delete: $e')));
      }
    }
  }

  Future<void> _openPostModal() async {
    final titleCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final busCtrl = TextEditingController();
    final locCtrl = TextEditingController();
    final contactCtrl = TextEditingController();
    CompressedImageResult? selectedImage;
    bool notifyAll = true;
    bool isSubmitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          Future<void> pickPhoto(ImageSource source) async {
            final res = await pickAndCompressImage(
              context: ctx,
              source: source,
              maxDim: 1024,
              maxBytes: 220000,
            );
            if (res != null) {
              setModalState(() => selectedImage = res);
            }
          }

          Future<void> submit() async {
            final title = titleCtrl.text.trim();
            final note = noteCtrl.text.trim();
            if (selectedImage == null) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Please attach a photo of the found item.')),
              );
              return;
            }
            if (title.isEmpty || note.isEmpty) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Please enter an item name and pickup note.')),
              );
              return;
            }

            final uid = FirebaseAuth.instance.currentUser?.uid;
            if (uid == null) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Please sign in again to post.')),
              );
              return;
            }

            setModalState(() => isSubmitting = true);
            try {
              final profile = extractPublicProfileSnapshot(
                userData: widget.userData,
                uid: uid,
                fallbackRole: 'student',
              );
              final busText = busCtrl.text.trim();
              final locText = locCtrl.text.trim();
              final contactText = contactCtrl.text.trim();

              final batch = FirebaseFirestore.instance.batch();
              final itemRef = FirebaseFirestore.instance.collection('lost_and_found').doc();

              batch.set(itemRef, {
                'title': title,
                'note': note,
                'busNumber': busText,
                'locationFound': locText,
                'imageBase64': selectedImage!.base64,
                'status': 'Available',
                'uploaderUid': uid,
                'uploaderName': profile['name']!,
                'uploaderRole': profile['role']!,
                'uploaderRegNo': profile['regNo']!,
                'uploaderDepartment': profile['department']!,
                'uploaderYear': profile['year']!,
                'uploaderContact': contactText,
                'uploaderPhoto': profile['photo']!,
                'createdAt': FieldValue.serverTimestamp(),
                'updatedAt': FieldValue.serverTimestamp(),
              });

              if (notifyAll) {
                final notifRef = FirebaseFirestore.instance.collection('user_notifications').doc();
                final bodyPreview = note.length > 100 ? '${note.substring(0, 100)}...' : note;
                batch.set(notifRef, {
                  'title': 'Lost & Found: $title',
                  'body': '${profile['name']} posted: $bodyPreview',
                  'type': 'lost_found',
                  'priority': 'Normal',
                  'refCollection': 'lost_and_found',
                  'refId': itemRef.id,
                  'hasImage': true,
                  'hasPdf': false,
                  'createdAt': FieldValue.serverTimestamp(),
                  'createdBy': uid,
                });
              }

              await batch.commit();
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Lost & Found item posted for all students!')),
                );
              }
            } catch (e) {
              setModalState(() => isSubmitting = false);
              if (ctx.mounted) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('Failed to post item: $e')),
                );
              }
            }
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                14,
                20,
                MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey.shade300,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Post Found Item',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Photo is compressed & stored as Base64 so all students can view it immediately.',
                      style: TextStyle(fontSize: 12.5, color: Colors.black54),
                    ),
                    const SizedBox(height: 16),
                    if (selectedImage != null) ...[
                      Stack(
                        children: [
                          buildBase64Photo(
                            selectedImage!.base64,
                            height: 180,
                            width: double.infinity,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          Positioned(
                            top: 8,
                            right: 8,
                            child: IconButton.filled(
                              onPressed: () => setModalState(() => selectedImage = null),
                              icon: const Icon(Icons.close_rounded, size: 18),
                              style: IconButton.styleFrom(backgroundColor: Colors.black87),
                            ),
                          ),
                          Positioned(
                            bottom: 8,
                            left: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'Compressed · ${selectedImage!.formattedSize}',
                                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ] else
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => pickPhoto(ImageSource.gallery),
                              icon: const Icon(Icons.photo_library_rounded),
                              label: const Text('Choose Photo'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => pickPhoto(ImageSource.camera),
                              icon: const Icon(Icons.camera_alt_rounded),
                              label: const Text('Take Photo'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: titleCtrl,
                      decoration: _inputDec('Item Name *', 'e.g., Blue Milton Water Bottle / ID Card'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: noteCtrl,
                      maxLines: 3,
                      decoration: _inputDec(
                        'Pickup Note *',
                        'e.g., Found near rear seat. Collect by tomorrow morning at Main Gate.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: busCtrl,
                            decoration: _inputDec('Bus No. (Optional)', 'e.g., Bus 42'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: locCtrl,
                            decoration: _inputDec('Where Found', 'e.g., Bay 4'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: contactCtrl,
                      decoration: _inputDec(
                        'Contact / Pickup Point (Optional)',
                        'e.g., Block 5 Room 204 or Transport Desk',
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: notifyAll,
                      onChanged: (v) => setModalState(() => notifyAll = v),
                      title: const Text(
                        'Notify all students in Alerts tab',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: isSubmitting ? null : submit,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        child: isSubmitting
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                              )
                            : const Text(
                                'Publish Lost & Found Item',
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  InputDecoration _inputDec(String label, String hint) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: const Color(0xFFF7F7FA),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
    );
  }
}
