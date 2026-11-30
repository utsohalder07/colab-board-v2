import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import '../models.dart';
import 'board_controller.dart';

const Map<String, int> kBackgroundColors = {
  'blank': 0xFFFFFFFF,
  'grid': 0xFFFFFFFF,
  'dots': 0xFFFFFFFF,
  'lined': 0xFFFFFDF5,
  'dark': 0xFF22312B, // chalkboard
};

class BoardPainter extends CustomPainter {
  BoardPainter(this.c) : super(repaint: c.repaint);
  final BoardController c;

  @override
  void paint(Canvas canvas, Size size) {
    final bgColor = Color(kBackgroundColors[c.background] ?? 0xFFFFFFFF);
    canvas.drawRect(Offset.zero & size, Paint()..color = bgColor);

    canvas.save();
    canvas.translate(c.offset.dx, c.offset.dy);
    canvas.scale(c.scale);
    final visible = Rect.fromPoints(c.toWorld(Offset.zero), c.toWorld(size.bottomRight(Offset.zero)));
    _paintPattern(canvas, visible);

    // Ink layer: the pixel eraser (BlendMode.clear) only erases ink, not the background.
    canvas.saveLayer(visible.inflate(50), Paint());
    canvas.drawPicture(_committed());
    for (final id in c.liveIds) {
      final it = c.items[id];
      if (it != null) paintItem(canvas, it);
    }
    if (c.floatingIds.isNotEmpty) {
      canvas.save();
      canvas.translate(c.dragDelta.dx, c.dragDelta.dy);
      for (final id in c.floatingIds) {
        final it = c.items[id];
        if (it != null) paintItem(canvas, it);
      }
      canvas.restore();
    }
    if (c.draft != null) paintItem(canvas, c.draft!);
    canvas.restore();

    _paintSelection(canvas);
    _paintLasso(canvas);
    _paintPointers(canvas);
    canvas.restore();
  }

  /// Finished items are recorded once into a Picture and replayed every frame,
  /// so drawing stays smooth even with thousands of strokes.
  ui.Picture _committed() {
    if (c.cache == null || c.cacheVersion != c.version) {
      final rec = ui.PictureRecorder();
      final pc = Canvas(rec);
      for (final it in c.items.values) {
        if (c.liveIds.contains(it.id) || c.floatingIds.contains(it.id)) continue;
        paintItem(pc, it);
      }
      c.cache?.dispose();
      c.cache = rec.endRecording();
      c.cacheVersion = c.version;
    }
    return c.cache!;
  }

  void _paintPattern(Canvas canvas, Rect r) {
    final bg = c.background;
    if (bg == 'blank' || bg == 'dark') return;
    const gap = 40.0;
    if (gap * c.scale < 10) return; // too dense when zoomed far out
    final stroke = 1 / c.scale;
    final startX = (r.left / gap).floor() * gap;
    final startY = (r.top / gap).floor() * gap;
    if (bg == 'grid') {
      final p = Paint()
        ..color = const Color(0xFFE3E7EE)
        ..strokeWidth = stroke;
      for (var x = startX; x <= r.right; x += gap) {
        canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), p);
      }
      for (var y = startY; y <= r.bottom; y += gap) {
        canvas.drawLine(Offset(r.left, y), Offset(r.right, y), p);
      }
    } else if (bg == 'lined') {
      final p = Paint()
        ..color = const Color(0xFFB8D4F0)
        ..strokeWidth = stroke;
      for (var y = startY; y <= r.bottom; y += gap) {
        canvas.drawLine(Offset(r.left, y), Offset(r.right, y), p);
      }
    } else if (bg == 'dots') {
      final pts = <Offset>[];
      for (var x = startX; x <= r.right; x += gap) {
        for (var y = startY; y <= r.bottom; y += gap) {
          pts.add(Offset(x, y));
        }
      }
      canvas.drawPoints(
          ui.PointMode.points,
          pts,
          Paint()
            ..color = const Color(0xFFB0B7C3)
            ..strokeWidth = 3 / c.scale
            ..strokeCap = StrokeCap.round);
    }
  }

  void _paintSelection(Canvas canvas) {
    if (c.selection.isEmpty) return;
    final b = c.selectionBounds();
    if (b == null) return;
    final r = b.shift(c.dragDelta).inflate(8 / c.scale);
    final rr = RRect.fromRectAndRadius(r, Radius.circular(6 / c.scale));
    canvas.drawRRect(rr, Paint()..color = const Color(0x142196F3));
    canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 / c.scale
          ..color = const Color(0xFF2196F3));
  }

  void _paintLasso(Canvas canvas) {
    final path = c.lassoPath;
    if (path == null || path.length < 2) return;
    final p = Path()..addPolygon(path, false);
    canvas.drawPath(
        p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 / c.scale
          ..color = const Color(0xFF2196F3));
  }

  void _paintPointers(Canvas canvas) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _paintLaser(canvas, c.myLaser, now);
    c.remotePointers.forEach((uid, rp) {
      _paintLaser(canvas, rp.trail, now);
      if (rp.flag == 0) return;
      final user = c.users[uid];
      final color = Color(user?.color ?? 0xFF2196F3);
      final s = 1 / c.scale; // constant size on screen
      if (rp.flag == 1) {
        canvas.drawCircle(rp.pos, 6 * s, Paint()..color = color);
        canvas.drawCircle(
            rp.pos,
            6 * s,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2 * s
              ..color = const Color(0xFFFFFFFF));
      }
      if (user != null) {
        final tp = TextPainter(
          text: TextSpan(
              text: ' ${user.name} ',
              style: TextStyle(
                  color: const Color(0xFFFFFFFF),
                  fontSize: 12 * s,
                  fontWeight: FontWeight.w600,
                  backgroundColor: color)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, rp.pos + Offset(10 * s, 8 * s));
      }
    });
  }

  void _paintLaser(Canvas canvas, List<TrailPoint> trail, int now) {
    if (trail.isEmpty) return;
    final s = 1 / c.scale;
    for (var i = 1; i < trail.length; i++) {
      final age = (now - trail[i].t) / 700.0;
      final a = (1 - age).clamp(0.0, 1.0).toDouble();
      canvas.drawLine(
          trail[i - 1].p,
          trail[i].p,
          Paint()
            ..color = Color(withAlpha(0xFFFF1744, a * 0.8))
            ..strokeWidth = 6 * s * (0.4 + 0.6 * a)
            ..strokeCap = StrokeCap.round);
    }
    final head = trail.last;
    if (now - head.t < 150) {
      canvas.drawCircle(head.p, 14 * s, Paint()..color = const Color(0x55FF1744));
      canvas.drawCircle(head.p, 6 * s, Paint()..color = const Color(0xFFFF1744));
    }
  }

  @override
  bool shouldRepaint(covariant BoardPainter old) => true;
}

// ====================================================================== items

void paintItem(Canvas canvas, BoardItem it) {
  switch (it.kind) {
    case 'stroke':
      _paintStroke(canvas, it);
      break;
    case 'shape':
      _paintShape(canvas, it);
      break;
    case 'text':
      it.textPainter().paint(canvas, Offset(it.x1, it.y1));
      break;
    case 'note':
      _paintNote(canvas, it);
      break;
  }
}

/// Smooth path through the points (quadratic curves between midpoints).
Path _smoothPath(BoardItem it) {
  final path = Path();
  final n = it.pointCount;
  if (n == 0) return path;
  path.moveTo(it.point(0).dx, it.point(0).dy);
  if (n == 1) {
    path.lineTo(it.point(0).dx + 0.01, it.point(0).dy);
    return path;
  }
  for (var i = 1; i < n - 1; i++) {
    final p = it.point(i), q = it.point(i + 1);
    path.quadraticBezierTo(p.dx, p.dy, (p.dx + q.dx) / 2, (p.dy + q.dy) / 2);
  }
  path.lineTo(it.point(n - 1).dx, it.point(n - 1).dy);
  return path;
}

bool _hasPressure(BoardItem it) {
  for (var i = 0; i < it.pointCount; i++) {
    if ((it.pressure(i) - 1).abs() > 0.02) return true;
  }
  return false;
}

void _paintStroke(Canvas canvas, BoardItem it) {
  if (it.pointCount == 0) return;
  final tool = it.tool;

  if (tool == 'eraser') {
    canvas.drawPath(
        _smoothPath(it),
        Paint()
          ..blendMode = BlendMode.clear
          ..style = PaintingStyle.stroke
          ..strokeWidth = it.width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
    return;
  }

  final color = Color(withAlpha(it.color, 1));
  final translucent = it.opacity < 0.99;
  final isHighlighter = tool == 'highlighter';

  // Translucent strokes are drawn opaque into their own layer, then the whole
  // layer is faded. That way overlapping parts of one stroke don't get darker.
  if (translucent || isHighlighter) {
    canvas.saveLayer(
        it.bounds().inflate(it.width),
        Paint()
          ..color = Color(withAlpha(0xFF000000, it.opacity))
          ..blendMode = isHighlighter ? BlendMode.multiply : BlendMode.srcOver);
  }

  final pressureTool = tool == 'fountain' || tool == 'pencil';
  if (pressureTool && it.pointCount > 1) {
    final usePressure = _hasPressure(it);
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    var prevW = it.width;
    for (var i = 1; i < it.pointCount; i++) {
      final a = it.point(i - 1), b = it.point(i);
      double w;
      if (usePressure) {
        final p = it.pressure(i);
        w = tool == 'fountain' ? it.width * (0.25 + 1.25 * p) : it.width * (0.5 + 0.8 * p);
      } else if (tool == 'fountain') {
        // Finger: faster movement = thinner line, like a real nib.
        final speed = (b - a).distance;
        w = it.width * (1.5 - speed / (it.width * 4)).clamp(0.35, 1.3).toDouble();
      } else {
        w = it.width;
      }
      w = prevW + (w - prevW) * 0.4; // smooth width changes
      prevW = w;
      canvas.drawLine(a, b, paint..strokeWidth = w);
    }
    if (tool == 'pencil') _pencilGrain(canvas, it);
  } else {
    canvas.drawPath(
        _smoothPath(it),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = it.width
          ..strokeCap = isHighlighter ? StrokeCap.square : StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
    if (tool == 'pencil') _pencilGrain(canvas, it);
  }

  if (translucent || isHighlighter) canvas.restore();
}

/// Little speckles along the line make it look like graphite.
void _pencilGrain(Canvas canvas, BoardItem it) {
  final rnd = math.Random(it.id.hashCode);
  final pts = <Offset>[];
  for (var i = 0; i < it.pointCount; i++) {
    final p = it.point(i);
    for (var k = 0; k < 2; k++) {
      pts.add(p + Offset((rnd.nextDouble() - 0.5) * it.width * 1.6,
          (rnd.nextDouble() - 0.5) * it.width * 1.6));
    }
  }
  canvas.drawPoints(
      ui.PointMode.points,
      pts,
      Paint()
        ..color = Color(withAlpha(it.color, 0.35))
        ..strokeWidth = math.max(0.8, it.width * 0.35)
        ..strokeCap = StrokeCap.round);
}

void _paintShape(Canvas canvas, BoardItem it) {
  final a = Offset(it.x1, it.y1), b = Offset(it.x2, it.y2);
  final stroke = Paint()
    ..color = Color(it.color)
    ..style = PaintingStyle.stroke
    ..strokeWidth = it.width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final fill = Paint()..color = Color(withAlpha(it.color, 0.25));
  final rect = Rect.fromPoints(a, b);
  switch (it.shape) {
    case 'line':
      canvas.drawLine(a, b, stroke);
      break;
    case 'arrow':
      canvas.drawLine(a, b, stroke);
      final d = b - a;
      if (d.distance > 1) {
        final ang = math.atan2(d.dy, d.dx);
        final head = math.max(14.0, it.width * 4);
        for (final s in [-0.45, 0.45]) {
          canvas.drawLine(
              b, b - Offset(math.cos(ang + s), math.sin(ang + s)) * head, stroke);
        }
      }
      break;
    case 'rect':
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      if (it.fill) canvas.drawRRect(rr, fill);
      canvas.drawRRect(rr, stroke);
      break;
    default:
      if (it.fill) canvas.drawOval(rect, fill);
      canvas.drawOval(rect, stroke);
  }
}

void _paintNote(Canvas canvas, BoardItem it) {
  final r = it.bounds();
  final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
  canvas.drawRRect(rr.shift(const Offset(0, 3)), Paint()..color = const Color(0x33000000));
  canvas.drawRRect(rr, Paint()..color = Color(it.color));
  it.textPainter().paint(canvas, Offset(it.x1 + 14, it.y1 + 14));
}
