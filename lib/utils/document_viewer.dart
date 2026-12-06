import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

const _settingsChannel = MethodChannel('com.sistcap.bus/settings');

Future<void> openAttachedPdf({
  required BuildContext context,
  String? pdfUrl,
  String? pdfBase64,
  String? fileName,
}) async {
  try {
    final trimmedUrl = pdfUrl?.trim() ?? '';
    if (trimmedUrl.isNotEmpty) {
      final uri = Uri.tryParse(trimmedUrl);
      if (uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
      throw Exception('Could not open PDF URL.');
    }

    final rawBase64 = pdfBase64?.trim() ?? '';
    if (rawBase64.isNotEmpty) {
      final bytes = base64Decode(rawBase64);
      final dir = await getTemporaryDirectory();
      final cleanName = (fileName != null && fileName.trim().isNotEmpty)
          ? fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')
          : 'sistcap_document.pdf';
      final pdfFile = File('${dir.path}/$cleanName');
      await pdfFile.writeAsBytes(bytes, flush: true);

      await _settingsChannel.invokeMethod('openPdfFile', {'path': pdfFile.path});
      return;
    }

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No PDF attached to this item.')),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to open PDF: $e')),
      );
    }
  }
}

Widget buildAttachedImage({
  String? imageUrl,
  String? imageBase64,
  double height = 180,
}) {
  final rawBase64 = imageBase64?.trim() ?? '';
  final trimmedUrl = imageUrl?.trim() ?? '';

  if (rawBase64.isEmpty && trimmedUrl.isEmpty) {
    return const SizedBox.shrink();
  }

  Widget imageWidget;
  if (rawBase64.isNotEmpty) {
    try {
      final bytes = base64Decode(rawBase64);
      imageWidget = Image.memory(
        bytes,
        height: height,
        width: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _imageFallback(),
      );
    } catch (_) {
      imageWidget = _imageFallback();
    }
  } else {
    imageWidget = Image.network(
      trimmedUrl,
      height: height,
      width: double.infinity,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => _imageFallback(),
    );
  }

  return ClipRRect(
    borderRadius: BorderRadius.circular(14),
    child: imageWidget,
  );
}

Widget _imageFallback() {
  return Container(
    height: 120,
    width: double.infinity,
    color: Colors.grey.shade200,
    alignment: Alignment.center,
    child: const Icon(Icons.broken_image_outlined, color: Colors.grey, size: 32),
  );
}
