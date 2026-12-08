import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

const MethodChannel _mediaChannel = MethodChannel('com.sistcap.bus/settings');
final ImagePicker _picker = ImagePicker();

class CompressedImageResult {
  final String base64;
  final int byteLength;

  const CompressedImageResult({
    required this.base64,
    required this.byteLength,
  });

  String get formattedSize {
    if (byteLength < 1024) return '$byteLength B';
    return '${(byteLength / 1024).toStringAsFixed(0)} KB';
  }
}

/// Picks an image from [source] and natively compresses it to JPEG Base64
/// so it fits comfortably within Firestore document size limits.
Future<CompressedImageResult?> pickAndCompressImage({
  required BuildContext context,
  required ImageSource source,
  int maxDim = 1024,
  int maxBytes = 175000,
}) async {
  final XFile? picked = await _picker.pickImage(
    source: source,
    maxWidth: maxDim.toDouble(),
    maxHeight: maxDim.toDouble(),
    imageQuality: 85,
  );
  if (picked == null) return null;

  try {
    final result = await _mediaChannel.invokeMapMethod<String, dynamic>(
      'compressImageToBase64',
      {
        'path': picked.path,
        'maxDim': maxDim,
        'maxBytes': maxBytes,
      },
    );
    final b64 = result?['base64']?.toString() ?? '';
    final bytes = (result?['byteLength'] as num?)?.toInt() ?? 0;
    if (b64.isNotEmpty) {
      return CompressedImageResult(base64: b64, byteLength: bytes);
    }
  } catch (e) {
    debugPrint('Native compression fallback triggered: $e');
  }

  // Fallback if platform channel isn't available
  final rawBytes = await File(picked.path).readAsBytes();
  if (rawBytes.length > 420000) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Selected image is too large. Please pick a smaller photo.'),
        ),
      );
    }
    return null;
  }
  return CompressedImageResult(
    base64: base64Encode(rawBytes),
    byteLength: rawBytes.length,
  );
}

/// Extracts non-sensitive uploader/reporter profile fields from cached ID data.
Map<String, String> extractPublicProfileSnapshot({
  required Map<String, dynamic> userData,
  required String uid,
  required String fallbackRole,
}) {
  String findFirst(List<String> exactKeys, List<String> fuzzyFragments) {
    for (final key in exactKeys) {
      final v = userData[key]?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    for (final entry in userData.entries) {
      final kLower = entry.key.toLowerCase();
      if (kLower == 'date of birth' || kLower == 'dob') continue;
      if (fuzzyFragments.any((f) => kLower.contains(f))) {
        final v = entry.value?.toString().trim() ?? '';
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }

  final name = findFirst(['Name', 'Student Name', 'Staff Name'], ['name']);
  final regNo = findFirst(
    ['Registration Number', 'Register Number', 'Employee ID', 'ID Number', 'Staff ID'],
    ['registration', 'register', 'employee', 'staff id'],
  );
  final department = findFirst(
    ['Department', 'Branch', 'Course', 'Programme', 'Designation'],
    ['dept', 'department', 'branch', 'course', 'programme', 'designation'],
  );
  final year = findFirst(
    ['Year', 'Batch', 'Period', 'Duration', 'Semester', 'Section'],
    ['year', 'batch', 'duration', 'semester'],
  );
  final rawRole = (userData['role']?.toString().trim().toLowerCase() ?? fallbackRole);
  final role = (rawRole == 'staff' || rawRole == 'admin') ? rawRole : 'student';
  final photo = userData['Photo']?.toString().trim() ?? '';

  return {
    'uid': uid,
    'name': name.isNotEmpty ? name : (regNo.isNotEmpty ? regNo : 'Campus User'),
    'role': role,
    'regNo': regNo,
    'department': department,
    'year': year,
    'photo': photo,
  };
}

String formatFirestoreTimestamp(dynamic ts) {
  if (ts is! Timestamp) return 'Just now';
  final dt = ts.toDate();
  final diff = DateTime.now().difference(dt);
  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final month = dt.month.toString().padLeft(2, '0');
  final day = dt.day.toString().padLeft(2, '0');
  return '$day/$month/${dt.year}';
}

Widget buildBase64Photo(
  String base64Str, {
  double? height,
  double? width,
  BoxFit fit = BoxFit.cover,
  BorderRadius? borderRadius,
}) {
  Widget child;
  try {
    final bytes = base64Decode(base64Str.trim());
    child = Image.memory(
      bytes,
      height: height,
      width: width,
      fit: fit,
      errorBuilder: (_, _, _) => Container(
        height: height ?? 160,
        width: width ?? double.infinity,
        color: Colors.grey.shade200,
        alignment: Alignment.center,
        child: const Icon(Icons.broken_image_outlined, color: Colors.grey, size: 32),
      ),
    );
  } catch (_) {
    child = Container(
      height: height ?? 160,
      width: width ?? double.infinity,
      color: Colors.grey.shade200,
      alignment: Alignment.center,
      child: const Icon(Icons.broken_image_outlined, color: Colors.grey, size: 32),
    );
  }

  if (borderRadius != null) {
    return ClipRRect(borderRadius: borderRadius, child: child);
  }
  return child;
}

void showBase64ImagePreview(
  BuildContext context, {
  required String base64Str,
  String title = 'Photo Preview',
}) {
  showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.black,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                ),
              ],
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.7,
            ),
            child: InteractiveViewer(
              minScale: 0.8,
              maxScale: 4.0,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                child: buildBase64Photo(
                  base64Str,
                  fit: BoxFit.contain,
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
