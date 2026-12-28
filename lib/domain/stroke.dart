import 'dart:ui';

class StrokePoint {
  const StrokePoint({
    required this.x,
    required this.y,
    this.pressure = 0.5,
    this.timestampMs = 0,
  });

  final double x;
  final double y;
  final double pressure;
  final int timestampMs;

  Offset get offset => Offset(x, y);

  List<num> toJsonList() => <num>[x, y, pressure, timestampMs];

  factory StrokePoint.fromJsonList(List<dynamic> list) {
    return StrokePoint(
      x: (list[0] as num).toDouble(),
      y: (list[1] as num).toDouble(),
      pressure: list.length > 2 ? (list[2] as num).toDouble() : 0.5,
      timestampMs: list.length > 3 ? (list[3] as num).toInt() : 0,
    );
  }
}

class Stroke {
  const Stroke({
    required this.id,
    this.tool = 'fountain',
    required this.colorArgb,
    this.sizeLevel = 15,
    required this.points,
  });

  final String id;
  final String tool;
  final int colorArgb;
  final int sizeLevel;
  final List<StrokePoint> points;

  Color get color => Color(colorArgb);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'tool': tool,
    'color': '#${colorArgb.toRadixString(16).padLeft(8, '0').toUpperCase()}',
    'sizeLevel': sizeLevel,
    'points': points.map((p) => p.toJsonList()).toList(),
  };

  factory Stroke.fromJson(Map<String, dynamic> json) {
    final rawColor = json['color'];
    int argb = 0xFF000000;
    if (rawColor is int) {
      argb = rawColor;
    } else if (rawColor is String) {
      final hex = rawColor.replaceFirst('#', '');
      argb = int.tryParse(hex, radix: 16) ?? 0xFF000000;
    }

    final rawPoints = (json['points'] as List<dynamic>? ?? const <dynamic>[]);
    return Stroke(
      id: json['id'] as String? ?? '',
      tool: json['tool'] as String? ?? 'fountain',
      colorArgb: argb,
      sizeLevel: (json['sizeLevel'] as num?)?.toInt() ?? 15,
      points: rawPoints
          .whereType<List<dynamic>>()
          .map(StrokePoint.fromJsonList)
          .toList(),
    );
  }
}
