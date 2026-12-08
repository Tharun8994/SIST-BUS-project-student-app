/// Represents a latitude/longitude pair without binding to a specific map SDK.
class CampusLatLng {
  final double lat;
  final double lng;

  const CampusLatLng(this.lat, this.lng);

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng};
}

/// Offline + Admin-synced campus building, department, hostel, or event POI.
class CampusBlock {
  final String id;
  final String name;
  final String shortCode;
  final String category;
  final double lat;
  final double lng;
  final double height;
  final String color;
  final String departments;
  final String description;
  final String source;
  final bool isEvent;

  const CampusBlock({
    required this.id,
    required this.name,
    required this.shortCode,
    required this.category,
    required this.lat,
    required this.lng,
    this.height = 14.0,
    this.color = '#2563EB',
    this.departments = '',
    this.description = '',
    this.source = 'baseline',
    this.isEvent = false,
  });

  factory CampusBlock.fromJson(
    Map<String, dynamic> json, {
    String? docId,
    String defaultSource = 'baseline',
  }) {
    final category = (json['category'] ?? 'Academic').toString().trim();
    return CampusBlock(
      id: (docId ?? json['id'] ?? '').toString().trim(),
      name: (json['name'] ?? 'Campus Block').toString().trim(),
      shortCode: (json['shortCode'] ?? json['short_code'] ?? 'BLK')
          .toString()
          .trim()
          .toUpperCase(),
      category: category.isEmpty ? 'Academic' : category,
      lat: _toDouble(json['lat'], 12.8735),
      lng: _toDouble(json['lng'], 80.2199),
      height: _toDouble(json['height'], 14.0).clamp(4.0, 48.0),
      color: _normalizeHexColor(
        (json['color'] ?? '').toString().trim(),
        category,
      ),
      departments: (json['departments'] ?? '').toString().trim(),
      description: (json['description'] ?? '').toString().trim(),
      source: (json['source'] ?? defaultSource).toString().trim(),
      isEvent: json['isEvent'] == true || json['is_event'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'shortCode': shortCode,
        'category': category,
        'lat': lat,
        'lng': lng,
        'height': height,
        'color': color,
        'departments': departments,
        'description': description,
        'source': source,
        'isEvent': isEvent,
      };

  CampusBlock copyWith({
    String? id,
    String? name,
    String? shortCode,
    String? category,
    double? lat,
    double? lng,
    double? height,
    String? color,
    String? departments,
    String? description,
    String? source,
    bool? isEvent,
  }) {
    return CampusBlock(
      id: id ?? this.id,
      name: name ?? this.name,
      shortCode: shortCode ?? this.shortCode,
      category: category ?? this.category,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      height: height ?? this.height,
      color: color ?? this.color,
      departments: departments ?? this.departments,
      description: description ?? this.description,
      source: source ?? this.source,
      isEvent: isEvent ?? this.isEvent,
    );
  }

  /// Checks whether this block matches a student's search query across name,
  /// block code, departments, category, or description.
  bool matchesQuery(String rawQuery) {
    final query = _normalizeSearchText(rawQuery);
    if (query.isEmpty) return true;

    final haystack = _normalizeSearchText(
      '$name $shortCode $departments $category $description',
    );
    if (haystack.contains(query)) return true;

    final tokens = query.split(' ').where((t) => t.isNotEmpty);
    return tokens.every(haystack.contains);
  }

  static double _toDouble(dynamic value, double fallback) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  static String _normalizeSearchText(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
  }

  static String _normalizeHexColor(String raw, String category) {
    if (RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(raw)) {
      return raw.toUpperCase();
    }
    return defaultColorForCategory(category);
  }

  static String defaultColorForCategory(String category) {
    switch (category.toLowerCase()) {
      case 'admin':
        return '#7C3AED';
      case 'research':
        return '#0D9488';
      case 'hostel':
        return '#D97706';
      case 'amenities':
        return '#EC4899';
      case 'sports':
        return '#16A34A';
      case 'transport':
        return '#EA580C';
      case 'event':
        return '#E11D48';
      case 'academic':
      default:
        return '#2563EB';
    }
  }
}

/// Offline pedestrian route calculation result inside Sathyabama campus.
class CampusRouteResult {
  final CampusBlock destination;
  final List<CampusLatLng> polylinePoints;
  final double distanceMeters;
  final int etaMinutes;
  final bool usedWalkwayGraph;
  final String compassDirection;

  const CampusRouteResult({
    required this.destination,
    required this.polylinePoints,
    required this.distanceMeters,
    required this.etaMinutes,
    required this.usedWalkwayGraph,
    required this.compassDirection,
  });

  String get formattedDistance => formatDistanceMeters(distanceMeters);

  String get summary {
    if (usedWalkwayGraph) {
      return 'Via campus walkways · $formattedDistance · $etaMinutes min walk ($compassDirection)';
    }
    return 'Direct campus direction · $formattedDistance · $etaMinutes min walk ($compassDirection)';
  }

  static String formatDistanceMeters(double meters) {
    if (meters < 1000) {
      return '${meters.round()} m';
    }
    return '${(meters / 1000).toStringAsFixed(2)} km';
  }
}
