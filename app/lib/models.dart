import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// Every drawing tool in the toolbar.
enum ToolType {
  hand,
  pen,
  pencil,
  fountain,
  marker,
  highlighter,
  eraser,
  strokeEraser,
  lasso,
  line,
  arrow,
  rect,
  ellipse,
  text,
  note,
  laser,
}

extension ToolInfo on ToolType {
  /// Tools that create a freehand stroke (sent live, point by point).
  bool get isStroke => const {
        ToolType.pen,
        ToolType.pencil,
        ToolType.fountain,
        ToolType.marker,
        ToolType.highlighter,
        ToolType.eraser,
      }.contains(this);

  bool get isShape => const {
        ToolType.line,
        ToolType.arrow,
        ToolType.rect,
        ToolType.ellipse,
      }.contains(this);

  bool get usesColor => isStroke && this != ToolType.eraser || isShape ||
      this == ToolType.text || this == ToolType.note;

  String get label => const {
        ToolType.hand: 'Move',
        ToolType.pen: 'Pen',
        ToolType.pencil: 'Pencil',
        ToolType.fountain: 'Fountain pen',
        ToolType.marker: 'Marker',
        ToolType.highlighter: 'Highlighter',
        ToolType.eraser: 'Eraser',
        ToolType.strokeEraser: 'Object eraser',
        ToolType.lasso: 'Lasso select',
        ToolType.line: 'Line',
        ToolType.arrow: 'Arrow',
        ToolType.rect: 'Rectangle',
        ToolType.ellipse: 'Circle',
        ToolType.text: 'Text',
        ToolType.note: 'Sticky note',
        ToolType.laser: 'Laser pointer',
      }[this]!;
}

/// Width / opacity remembered separately for each tool (like iPad).
class ToolSettings {
  ToolSettings(this.width, this.opacity, this.minWidth, this.maxWidth);
  double width;
  double opacity;
  final double minWidth;
  final double maxWidth;
}

Map<ToolType, ToolSettings> defaultToolSettings() => {
      ToolType.pen: ToolSettings(3, 1, 1, 20),
      ToolType.pencil: ToolSettings(2.5, 0.85, 1, 12),
      ToolType.fountain: ToolSettings(4, 1, 1, 20),
      ToolType.marker: ToolSettings(8, 1, 3, 40),
      ToolType.highlighter: ToolSettings(22, 0.35, 8, 60),
      ToolType.eraser: ToolSettings(24, 1, 6, 120),
      ToolType.strokeEraser: ToolSettings(16, 1, 6, 80),
      ToolType.line: ToolSettings(3, 1, 1, 20),
      ToolType.arrow: ToolSettings(3, 1, 1, 20),
      ToolType.rect: ToolSettings(3, 1, 1, 20),
      ToolType.ellipse: ToolSettings(3, 1, 1, 20),
      ToolType.text: ToolSettings(24, 1, 12, 96), // width = font size
    };

const kNoteColors = [0xFFFFF59D, 0xFFFFCC80, 0xFFA5D6A7, 0xFF90CAF9, 0xFFF48FB1];

/// Colors shown in the picker (iPad-like grid).
const kPaletteColors = [
  0xFF000000, 0xFF424242, 0xFF9E9E9E, 0xFFFFFFFF, 0xFF795548, 0xFF3E2723,
  0xFFD32F2F, 0xFFFF5252, 0xFFF57C00, 0xFFFFB300, 0xFFFFEB3B, 0xFFCDDC39,
  0xFF388E3C, 0xFF00C853, 0xFF009688, 0xFF00BCD4, 0xFF2196F3, 0xFF1A237E,
  0xFF3F51B5, 0xFF673AB7, 0xFF9C27B0, 0xFFE91E63, 0xFFFF80AB, 0xFFB388FF,
];

double _r1(double v) => (v * 10).roundToDouble() / 10; // 1 decimal = less data
double _num(dynamic v, [double d = 0]) => v is num ? v.toDouble() : d;
int _int(dynamic v, [int d = 0]) => v is num ? v.toInt() : d;

/// One object on the board: a stroke, shape, text or sticky note.
/// The same JSON format is used by the Python server.
class BoardItem {
  BoardItem({
    required this.id,
    required this.kind,
    this.uid = 0,
    this.tool = 'pen',
    this.shape = 'rect',
    this.color = 0xFF000000,
    this.width = 3,
    this.opacity = 1,
    this.fill = false,
    List<double>? pts,
    this.x1 = 0,
    this.y1 = 0,
    this.x2 = 0,
    this.y2 = 0,
    this.text = '',
  }) : pts = pts ?? <double>[];

  final String id;
  final String kind; // stroke | shape | text | note
  int uid;
  String tool; // stroke tool name
  String shape; // line | arrow | rect | ellipse
  int color; // ARGB
  double width; // stroke width, or font size for text
  double opacity;
  bool fill;
  List<double> pts; // stroke points: x, y, pressure, x, y, pressure ...
  double x1, y1, x2, y2; // shape corners; text / note use x1, y1
  String text;

  int get pointCount => pts.length ~/ 3;
  Offset point(int i) => Offset(pts[i * 3], pts[i * 3 + 1]);
  double pressure(int i) => pts[i * 3 + 2];

  void addPoint(Offset p, double pressure) {
    pts..add(_r1(p.dx))..add(_r1(p.dy))..add((pressure * 100).roundToDouble() / 100);
  }

  factory BoardItem.fromJson(Map<String, dynamic> j) {
    final k = j['k'] as String? ?? 'stroke';
    final isPositioned = k == 'text' || k == 'note';
    return BoardItem(
      id: j['id'].toString(),
      kind: k,
      uid: _int(j['uid']),
      tool: j['tool'] as String? ?? 'pen',
      shape: j['shape'] as String? ?? 'rect',
      color: _int(j['c'], 0xFF000000),
      width: _num(j[k == 'text' ? 'size' : 'w'], 3),
      opacity: _num(j['o'], 1),
      fill: j['fill'] == true,
      pts: ((j['pts'] as List?) ?? const []).map((e) => _num(e)).toList(),
      x1: _num(j[isPositioned ? 'x' : 'x1']),
      y1: _num(j[isPositioned ? 'y' : 'y1']),
      x2: _num(j['x2']),
      y2: _num(j['y2']),
      text: j['text'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    switch (kind) {
      case 'stroke':
        return {'id': id, 'k': kind, 'uid': uid, 'tool': tool, 'c': color,
          'w': width, 'o': opacity, 'pts': List<double>.of(pts)};
      case 'shape':
        return {'id': id, 'k': kind, 'uid': uid, 'shape': shape, 'c': color, 'w': width,
          'fill': fill, 'x1': _r1(x1), 'y1': _r1(y1), 'x2': _r1(x2), 'y2': _r1(y2)};
      case 'text':
        return {'id': id, 'k': kind, 'uid': uid, 'x': _r1(x1), 'y': _r1(y1),
          'text': text, 'c': color, 'size': width};
      default: // note
        return {'id': id, 'k': kind, 'uid': uid, 'x': _r1(x1), 'y': _r1(y1),
          'text': text, 'c': color};
    }
  }

  BoardItem copy({String? newId}) {
    final j = toJson();
    if (newId != null) j['id'] = newId;
    return BoardItem.fromJson(j);
  }

  void translate(Offset d) {
    if (kind == 'stroke') {
      for (var i = 0; i + 1 < pts.length; i += 3) {
        pts[i] += d.dx;
        pts[i + 1] += d.dy;
      }
    } else {
      x1 += d.dx;
      y1 += d.dy;
      x2 += d.dx;
      y2 += d.dy;
    }
  }

  // ------------------------------------------------------------ geometry
  static const noteWidth = 220.0;

  TextPainter textPainter() {
    final isNote = kind == 'note';
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: isNote ? const Color(0xFF212121) : Color(color),
          fontSize: isNote ? 18 : width,
          height: 1.25,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: isNote ? noteWidth - 28 : 800);
  }

  Rect bounds() {
    switch (kind) {
      case 'stroke':
        if (pts.isEmpty) return Rect.zero;
        var minX = pts[0], maxX = pts[0], minY = pts[1], maxY = pts[1];
        for (var i = 0; i + 1 < pts.length; i += 3) {
          minX = math.min(minX, pts[i]);
          maxX = math.max(maxX, pts[i]);
          minY = math.min(minY, pts[i + 1]);
          maxY = math.max(maxY, pts[i + 1]);
        }
        return Rect.fromLTRB(minX, minY, maxX, maxY).inflate(width);
      case 'shape':
        return Rect.fromPoints(Offset(x1, y1), Offset(x2, y2)).inflate(width + 12);
      case 'text':
        final textTp = textPainter();
        return Rect.fromLTWH(x1, y1, textTp.width, textTp.height);
      default:
        final tp = textPainter();
        return Rect.fromLTWH(x1, y1, noteWidth, math.max(140, tp.height + 28));
    }
  }

  /// Points used by lasso selection.
  List<Offset> samplePoints() {
    switch (kind) {
      case 'stroke':
        return [for (var i = 0; i < pointCount; i++) point(i)];
      case 'shape':
        return [Offset(x1, y1), Offset(x2, y2), Offset((x1 + x2) / 2, (y1 + y2) / 2)];
      default:
        return [bounds().center, Offset(x1, y1)];
    }
  }

  /// Is [p] within [r] of this item? (object eraser)
  bool hitTest(Offset p, double r) {
    if (!bounds().inflate(r).contains(p)) return false;
    switch (kind) {
      case 'stroke':
        final strokeTol = r + width / 2;
        if (pointCount == 1) return (point(0) - p).distance <= strokeTol;
        for (var i = 1; i < pointCount; i++) {
          if (distToSegment(p, point(i - 1), point(i)) <= strokeTol) return true;
        }
        return false;
      case 'shape':
        final tol = r + width / 2;
        final a = Offset(x1, y1), b = Offset(x2, y2);
        final rect = Rect.fromPoints(a, b);
        switch (shape) {
          case 'line':
          case 'arrow':
            return distToSegment(p, a, b) <= tol;
          case 'rect':
            if (fill && rect.contains(p)) return true;
            return distToSegment(p, rect.topLeft, rect.topRight) <= tol ||
                distToSegment(p, rect.topRight, rect.bottomRight) <= tol ||
                distToSegment(p, rect.bottomRight, rect.bottomLeft) <= tol ||
                distToSegment(p, rect.bottomLeft, rect.topLeft) <= tol;
          default: // ellipse
            final rx = math.max(rect.width / 2, 1.0), ry = math.max(rect.height / 2, 1.0);
            final nx = (p.dx - rect.center.dx) / rx, ny = (p.dy - rect.center.dy) / ry;
            final d = math.sqrt(nx * nx + ny * ny);
            if (fill && d <= 1) return true;
            return (d - 1).abs() * math.min(rx, ry) <= tol;
        }
      default:
        return true; // text / note: inside bounds
    }
  }
}

double distToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  var t = ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2;
  t = t < 0 ? 0.0 : (t > 1 ? 1.0 : t);
  return (p - (a + ab * t)).distance;
}

bool pointInPolygon(Offset p, List<Offset> poly) {
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.dy > p.dy) != (b.dy > p.dy) &&
        p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
      inside = !inside;
    }
  }
  return inside;
}

/// HSV (h: 0-360, s/v: 0-1) to ARGB int.
int hsvToArgb(double h, double s, double v, [double a = 1]) {
  final c = v * s;
  final x = c * (1 - ((h / 60) % 2 - 1).abs());
  final m = v - c;
  double r, g, b;
  if (h < 60) {
    r = c; g = x; b = 0;
  } else if (h < 120) {
    r = x; g = c; b = 0;
  } else if (h < 180) {
    r = 0; g = c; b = x;
  } else if (h < 240) {
    r = 0; g = x; b = c;
  } else if (h < 300) {
    r = x; g = 0; b = c;
  } else {
    r = c; g = 0; b = x;
  }
  int ch(double t) => clampInt(((t + m) * 255).round(), 0, 255);
  return (clampInt((a * 255).round(), 0, 255) << 24) | (ch(r) << 16) | (ch(g) << 8) | ch(b);
}

/// ARGB int to [h, s, v].
List<double> argbToHsv(int argb) {
  final r = ((argb >> 16) & 0xFF) / 255, g = ((argb >> 8) & 0xFF) / 255, b = (argb & 0xFF) / 255;
  final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
  final d = mx - mn;
  double h = 0;
  if (d != 0) {
    if (mx == r) {
      h = 60 * (((g - b) / d) % 6);
    } else if (mx == g) {
      h = 60 * ((b - r) / d + 2);
    } else {
      h = 60 * ((r - g) / d + 4);
    }
  }
  if (h < 0) h += 360;
  return [h, mx == 0 ? 0.0 : d / mx, mx];
}

int clampInt(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

int withAlpha(int argb, double a) => (clampInt((a * 255).round(), 0, 255) << 24) | (argb & 0xFFFFFF);

String hexOf(int argb) => '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class Participant {
  Participant(this.id, this.name, this.color);
  final int id;
  final String name;
  final int color;
}

class ChatMessage {
  ChatMessage(this.from, this.text, {this.mine = false});
  final String from; // '' = system message
  final String text;
  final bool mine;
}
