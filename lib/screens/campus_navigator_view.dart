import 'package:flutter/material.dart';

/// Placeholder tab kept ready for the upcoming Campus Navigator redesign.
class CampusNavigatorView extends StatelessWidget {
  const CampusNavigatorView({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFF2F2F7),
      width: double.infinity,
      height: double.infinity,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Icon(
              Icons.map_outlined,
              size: 32,
              color: Colors.grey.shade600,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Campus Navigator',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Map cleared — ready for the new layout.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              color: Colors.grey.shade600,
            ),
          ),
        ],
      ),
    );
  }
}
