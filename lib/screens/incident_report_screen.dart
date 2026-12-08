import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import '../utils/image_base64_helper.dart';

class IncidentReportScreen extends StatefulWidget {
  final Map<String, dynamic> userData;
  final int initialTab;

  const IncidentReportScreen({
    super.key,
    required this.userData,
    this.initialTab = 0,
  });

  @override
  State<IncidentReportScreen> createState() => _IncidentReportScreenState();
}

class _IncidentReportScreenState extends State<IncidentReportScreen> {
  static const List<String> _categories = [
    'Safety Issue',
    'Bus Delay / Route',
    'Driver / Staff',
    'Vehicle Condition',
    'Lost / Crowding',
    'Suggestion',
    'Other',
  ];

  late int _selectedTab;
  String _reportType = 'Incident'; // 'Incident' or 'Suggestion'
  String _category = 'Safety Issue';

  final _titleCtrl = TextEditingController();
  final _busCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final List<CompressedImageResult> _attachedImages = [];
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _selectedTab = widget.initialTab;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _busCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  String get _currentUid => FirebaseAuth.instance.currentUser?.uid ?? '';

  Future<void> _pickPhoto(ImageSource source) async {
    if (_attachedImages.length >= 3) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You can attach up to 3 images per report.')),
      );
      return;
    }
    final res = await pickAndCompressImage(
      context: context,
      source: source,
      maxDim: 960,
      maxBytes: 135000, // Keep <= 3 images comfortably inside Firestore 1 MiB limit
    );
    if (res != null && mounted) {
      setState(() => _attachedImages.add(res));
    }
  }

  Future<void> _submitReport() async {
    final title = _titleCtrl.text.trim();
    final desc = _descCtrl.text.trim();
    final busNumber = _busCtrl.text.trim();

    if (title.isEmpty || desc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a subject and detailed description.')),
      );
      return;
    }

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please sign in again to submit a report.')),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final profile = extractPublicProfileSnapshot(
        userData: widget.userData,
        uid: uid,
        fallbackRole: 'student',
      );
      final encodedList = _attachedImages.map((img) => img.base64).toList();

      await FirebaseFirestore.instance.collection('incident_reports').add({
        'title': title,
        'type': _reportType,
        'category': _category,
        'busNumber': busNumber,
        'description': desc,
        'imageBase64': encodedList.isNotEmpty ? encodedList.first : '',
        'imagesBase64': encodedList,
        'status': 'Pending',
        'reporterUid': uid,
        'reporterName': profile['name']!,
        'reporterRole': profile['role'] == 'staff' ? 'staff' : 'student',
        'reporterRegNo': profile['regNo']!,
        'reporterDepartment': profile['department']!,
        'reporterPhoto': profile['photo']!,
        'adminReply': '',
        'repliedBy': '',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;
      _titleCtrl.clear();
      _busCtrl.clear();
      _descCtrl.clear();
      setState(() {
        _attachedImages.clear();
        _isSubmitting = false;
        _selectedTab = 1;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Submitted to Admin! You will see replies here.')),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Submission failed: $e')),
        );
      }
    }
  }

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
          'Incident Report & Suggestions',
          style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 18.5),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  _segmentBtn('New Report', Icons.edit_note_rounded, 0),
                  _segmentBtn('My Reports & Replies', Icons.forum_rounded, 1),
                ],
              ),
            ),
          ),
          Expanded(
            child: _selectedTab == 0 ? _buildForm() : _buildMyReportsList(),
          ),
        ],
      ),
    );
  }

  Widget _segmentBtn(String label, IconData icon, int index) {
    final selected = _selectedTab == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedTab = index),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? Colors.black : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: selected ? Colors.white : Colors.black54),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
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

  Widget _buildForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      child: Container(
        padding: const EdgeInsets.all(18),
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
            const Text(
              'Submission Type',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: Colors.black87),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _typeCard(
                  label: 'Incident / Issue',
                  icon: Icons.report_problem_rounded,
                  color: Colors.redAccent,
                  selected: _reportType == 'Incident',
                  onTap: () => setState(() {
                    _reportType = 'Incident';
                    if (_category == 'Suggestion') _category = 'Safety Issue';
                  }),
                ),
                const SizedBox(width: 10),
                _typeCard(
                  label: 'Suggestion',
                  icon: Icons.lightbulb_rounded,
                  color: Colors.blueAccent,
                  selected: _reportType == 'Suggestion',
                  onTap: () => setState(() {
                    _reportType = 'Suggestion';
                    _category = 'Suggestion';
                  }),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              'Category',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: Colors.black87),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _categories.map((cat) {
                final selected = _category == cat;
                return ChoiceChip(
                  label: Text(cat),
                  selected: selected,
                  onSelected: (_) => setState(() => _category = cat),
                  selectedColor: Colors.black,
                  backgroundColor: const Color(0xFFF7F7FA),
                  labelStyle: TextStyle(
                    color: selected ? Colors.white : Colors.black87,
                    fontWeight: FontWeight.w600,
                    fontSize: 12.5,
                  ),
                  showCheckmark: false,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(color: selected ? Colors.black : Colors.grey.shade300),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _titleCtrl,
              decoration: _inputDec(
                _reportType == 'Incident' ? 'Issue Title *' : 'Suggestion Title *',
                _reportType == 'Incident'
                    ? 'e.g., Seat broken / Bus delayed near Tambaram'
                    : 'e.g., Add evening 5:30 PM shuttle trip',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _busCtrl,
              decoration: _inputDec('Bus Number (Optional)', 'e.g., Bus 42'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _descCtrl,
              maxLines: 4,
              decoration: _inputDec(
                'Details *',
                'Describe what happened, location, time, or your suggestion...',
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Attach Photos (Optional, up to 3)',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: Colors.black87),
                ),
                Text(
                  '${_attachedImages.length}/3',
                  style: const TextStyle(fontSize: 12, color: Colors.black54, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Photos are automatically compressed and encoded to Base64 for Admin review.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
            const SizedBox(height: 10),
            if (_attachedImages.isNotEmpty) ...[
              SizedBox(
                height: 108,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _attachedImages.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final item = _attachedImages[index];
                    return Stack(
                      children: [
                        GestureDetector(
                          onTap: () => showBase64ImagePreview(
                            context,
                            base64Str: item.base64,
                            title: 'Attachment ${index + 1}',
                          ),
                          child: buildBase64Photo(
                            item.base64,
                            height: 104,
                            width: 104,
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        Positioned(
                          top: 4,
                          right: 4,
                          child: GestureDetector(
                            onTap: () => setState(() => _attachedImages.removeAt(index)),
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: const BoxDecoration(
                                color: Colors.black87,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.close_rounded, color: Colors.white, size: 14),
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: 4,
                          left: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              item.formattedSize,
                              style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _attachedImages.length >= 3 ? null : () => _pickPhoto(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label: const Text('Gallery'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _attachedImages.length >= 3 ? null : () => _pickPhoto(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt_rounded, size: 18),
                    label: const Text('Camera'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _isSubmitting ? null : _submitReport,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                child: _isSubmitting
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                      )
                    : const Text(
                        'Send to Admin',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _typeCard({
    required String label,
    required IconData icon,
    required Color color,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? color.withValues(alpha: 0.1) : const Color(0xFFF7F7FA),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? color : Colors.grey.shade300,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: selected ? color : Colors.black54),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? color : Colors.black87,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMyReportsList() {
    if (_currentUid.isEmpty) {
      return const Center(child: Text('Sign in to view your reports.'));
    }

    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('incident_reports')
          .where('reporterUid', isEqualTo: _currentUid)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator(color: Colors.black));
        }
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Could not load reports: ${snapshot.error}', textAlign: TextAlign.center),
            ),
          );
        }

        final docs = List<QueryDocumentSnapshot>.from(snapshot.data?.docs ?? []);
        docs.sort((a, b) {
          final da = (a.data() as Map<String, dynamic>)['createdAt'] as Timestamp?;
          final db = (b.data() as Map<String, dynamic>)['createdAt'] as Timestamp?;
          return (db?.millisecondsSinceEpoch ?? 0).compareTo(da?.millisecondsSinceEpoch ?? 0);
        });

        if (docs.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.forum_outlined, size: 52, color: Colors.black26),
                  const SizedBox(height: 12),
                  const Text(
                    'No Reports Submitted Yet',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Any incident, bus issue, or suggestion you send will sync here with replies from Admin.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.black54, fontSize: 13.5),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => setState(() => _selectedTab = 0),
                    style: FilledButton.styleFrom(backgroundColor: Colors.black),
                    child: const Text('Create Report'),
                  ),
                ],
              ),
            ),
          );
        }

        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: docs.length,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            final data = docs[index].data() as Map<String, dynamic>;
            return _buildReportCard(data);
          },
        );
      },
    );
  }

  Widget _buildReportCard(Map<String, dynamic> data) {
    final title = data['title']?.toString() ?? 'Report';
    final type = data['type']?.toString() ?? 'Incident';
    final category = data['category']?.toString() ?? 'Other';
    final busNumber = data['busNumber']?.toString() ?? '';
    final description = data['description']?.toString() ?? '';
    final status = data['status']?.toString() ?? 'Pending';
    final adminReply = data['adminReply']?.toString().trim() ?? '';

    final List<String> photos = [];
    if (data['imagesBase64'] is List) {
      for (final item in data['imagesBase64']) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) photos.add(s);
      }
    } else {
      final single = data['imageBase64']?.toString().trim() ?? '';
      if (single.isNotEmpty) photos.add(single);
    }

    final Color statusColor = switch (status) {
      'Resolved' => const Color(0xFF34C759),
      'In Review' => Colors.blueAccent,
      'Closed' => Colors.grey,
      _ => Colors.orange,
    };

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
                  color: statusColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  status,
                  style: TextStyle(color: statusColor, fontWeight: FontWeight.w800, fontSize: 12),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$type · $category',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.black87),
                ),
              ),
              const Spacer(),
              Text(
                formatFirestoreTimestamp(data['createdAt']),
                style: const TextStyle(fontSize: 11.5, color: Colors.black45, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            title,
            style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: Colors.black),
          ),
          if (busNumber.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Bus: $busNumber',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.blueAccent),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            description,
            style: const TextStyle(fontSize: 14, color: Colors.black87, height: 1.45),
          ),
          if (photos.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 92,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: photos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, idx) => GestureDetector(
                  onTap: () => showBase64ImagePreview(
                    context,
                    base64Str: photos[idx],
                    title: '$title · Photo ${idx + 1}',
                  ),
                  child: buildBase64Photo(
                    photos[idx],
                    height: 90,
                    width: 90,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
          if (adminReply.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.blueAccent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.25)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.admin_panel_settings_rounded, size: 17, color: Colors.blueAccent),
                      const SizedBox(width: 6),
                      const Text(
                        'Admin Reply',
                        style: TextStyle(
                          color: Colors.blueAccent,
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        formatFirestoreTimestamp(data['repliedAt'] ?? data['updatedAt']),
                        style: const TextStyle(fontSize: 11, color: Colors.black54, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    adminReply,
                    style: const TextStyle(fontSize: 13.8, color: Colors.black87, height: 1.45),
                  ),
                ],
              ),
            ),
          ],
        ],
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
