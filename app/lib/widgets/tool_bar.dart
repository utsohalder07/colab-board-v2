import 'package:flutter/material.dart';

import '../board/board_controller.dart';
import '../board/board_painter.dart';
import '../models.dart';
import 'color_picker.dart';

const Map<ToolType, IconData> kToolIcons = {
  ToolType.hand: Icons.pan_tool_outlined,
  ToolType.pen: Icons.edit,
  ToolType.pencil: Icons.create_outlined,
  ToolType.fountain: Icons.history_edu,
  ToolType.marker: Icons.brush,
  ToolType.highlighter: Icons.border_color,
  ToolType.eraser: Icons.cleaning_services_outlined,
  ToolType.strokeEraser: Icons.layers_clear_outlined,
  ToolType.lasso: Icons.select_all,
  ToolType.line: Icons.horizontal_rule,
  ToolType.arrow: Icons.north_east,
  ToolType.rect: Icons.crop_square,
  ToolType.ellipse: Icons.circle_outlined,
  ToolType.text: Icons.text_fields,
  ToolType.note: Icons.sticky_note_2_outlined,
  ToolType.laser: Icons.adjust,
};

/// Floating iPad-style tool palette at the bottom of the board.
class ToolBar extends StatelessWidget {
  const ToolBar({super.key, required this.ctrl});
  final BoardController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shapeTool = ctrl.tool.isShape ? ctrl.tool : ctrl.lastShape;

    Widget divider() => Container(
        width: 1, height: 28, margin: const EdgeInsets.symmetric(horizontal: 6), color: scheme.outlineVariant);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Center(
        child: Material(
          elevation: 6,
          color: scheme.surface,
          borderRadius: BorderRadius.circular(30),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(children: [
              _tool(context, ToolType.hand),
              divider(),
              _tool(context, ToolType.pen),
              _tool(context, ToolType.pencil),
              _tool(context, ToolType.fountain),
              _tool(context, ToolType.marker),
              _tool(context, ToolType.highlighter),
              divider(),
              _tool(context, ToolType.eraser),
              _tool(context, ToolType.strokeEraser),
              _tool(context, ToolType.lasso),
              divider(),
              _tool(context, shapeTool),
              _tool(context, ToolType.text),
              _tool(context, ToolType.note),
              _tool(context, ToolType.laser),
              divider(),
              for (final c in ctrl.recentColors.take(4)) _colorDot(c),
              const SizedBox(width: 4),
              _colorButton(context),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _tool(BuildContext context, ToolType t) {
    final scheme = Theme.of(context).colorScheme;
    final selected = ctrl.tool == t;
    final showColor = t.usesColor && t != ToolType.note;
    return Tooltip(
      message: selected && _hasSettings(t) ? '${t.label} (tap again for options)' : t.label,
      child: InkResponse(
        radius: 26,
        onTap: () {
          if (selected && _hasSettings(t)) {
            showToolSettings(context, ctrl, t);
          } else {
            ctrl.selectTool(t);
          }
        },
        onLongPress: _hasSettings(t)
            ? () {
                ctrl.selectTool(t);
                showToolSettings(context, ctrl, t);
              }
            : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 44,
          height: 44,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Stack(alignment: Alignment.center, children: [
            Icon(kToolIcons[t], color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
            if (showColor && selected)
              Positioned(
                bottom: 5,
                child: Container(
                  width: 16,
                  height: 3,
                  decoration: BoxDecoration(color: Color(ctrl.color), borderRadius: BorderRadius.circular(2)),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  bool _hasSettings(ToolType t) => ctrl.settings.containsKey(t) || t == ToolType.note;

  Widget _colorDot(int c) {
    final selected = ctrl.color == c;
    return GestureDetector(
      onTap: () => ctrl.setColor(c),
      child: Container(
        width: 26,
        height: 26,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: Color(c),
          shape: BoxShape.circle,
          border: Border.all(color: selected ? Colors.blue : Colors.black26, width: selected ? 3 : 1),
        ),
      ),
    );
  }

  Widget _colorButton(BuildContext context) {
    return Tooltip(
      message: 'More colors',
      child: GestureDetector(
        onTap: () async {
          final c = await showColorPicker(context, ctrl.color);
          if (c != null) ctrl.setColor(c);
        },
        child: Container(
          width: 34,
          height: 34,
          padding: const EdgeInsets.all(3),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(colors: [
              Colors.red, Colors.orange, Colors.yellow, Colors.green,
              Colors.blue, Colors.purple, Colors.red,
            ]),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: Color(ctrl.color),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
          ),
        ),
      ),
    );
  }
}

/// Size / opacity / shape options for a tool (tap a selected tool again).
void showToolSettings(BuildContext context, BoardController ctrl, ToolType tool) {
  var current = tool;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
      final s = ctrl.settings[current];
      final hasOpacity = const {
        ToolType.pen, ToolType.pencil, ToolType.fountain, ToolType.marker, ToolType.highlighter,
      }.contains(current);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(current.isShape ? 'Shapes' : current.label, style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 12),
              if (current.isShape) ...[
                Wrap(spacing: 8, children: [
                  for (final t in [ToolType.line, ToolType.arrow, ToolType.rect, ToolType.ellipse])
                    ChoiceChip(
                      avatar: Icon(kToolIcons[t], size: 18),
                      label: Text(t.label),
                      selected: current == t,
                      onSelected: (_) {
                        current = t;
                        ctrl.selectTool(t);
                        setSheet(() {});
                      },
                    ),
                ]),
                if (current == ToolType.rect || current == ToolType.ellipse)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Fill shape'),
                    value: ctrl.fillShapes,
                    onChanged: (v) {
                      ctrl.fillShapes = v;
                      ctrl.toolSettingsChanged();
                      setSheet(() {});
                    },
                  ),
              ],
              if (current == ToolType.note) ...[
                const Text('Note color'),
                const SizedBox(height: 8),
                Wrap(spacing: 10, children: [
                  for (final c in kNoteColors)
                    GestureDetector(
                      onTap: () {
                        ctrl.noteColor = c;
                        ctrl.toolSettingsChanged();
                        setSheet(() {});
                      },
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Color(c),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                              color: ctrl.noteColor == c ? Colors.blue : Colors.black12,
                              width: ctrl.noteColor == c ? 3 : 1),
                        ),
                      ),
                    ),
                ]),
                const SizedBox(height: 8),
                const Text('Tap the board to place a note.'),
              ],
              if (s != null) ...[
                Text(current == ToolType.text ? 'Font size: ${s.width.round()}' : 'Size: ${s.width.toStringAsFixed(1)}'),
                Slider(
                  value: s.width.clamp(s.minWidth, s.maxWidth).toDouble(),
                  min: s.minWidth,
                  max: s.maxWidth,
                  onChanged: (v) {
                    s.width = v;
                    ctrl.toolSettingsChanged();
                    setSheet(() {});
                  },
                ),
              ],
              if (s != null && hasOpacity) ...[
                Text('Opacity: ${(s.opacity * 100).round()}%'),
                Slider(
                  value: s.opacity,
                  min: 0.1,
                  max: 1,
                  onChanged: (v) {
                    s.opacity = v;
                    ctrl.toolSettingsChanged();
                    setSheet(() {});
                  },
                ),
              ],
              if (s != null && (current.isStroke && current != ToolType.eraser))
                Container(
                  height: 70,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.black12),
                  ),
                  child: CustomPaint(painter: _StrokePreview(current, ctrl.color, s.width, s.opacity)),
                ),
              if (current == ToolType.strokeEraser)
                const Text('Erases whole strokes and objects you touch.'),
              if (current == ToolType.eraser)
                const Text('Erases pixels, like a real eraser. Tip: a stylus eraser end works too.'),
            ],
          ),
        ),
      );
    }),
  );
}

/// Draws a sample "S" curve with the tool, so you see size and opacity.
class _StrokePreview extends CustomPainter {
  _StrokePreview(this.tool, this.color, this.width, this.opacity);
  final ToolType tool;
  final int color;
  final double width, opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final item = BoardItem(id: 'preview', kind: 'stroke', tool: tool.name, color: color, width: width, opacity: opacity);
    const n = 40;
    for (var i = 0; i <= n; i++) {
      final t = i / n;
      final x = 24 + t * (size.width - 48);
      final y = size.height / 2 + (t < 0.5 ? -1 : 1) * 14 * (1 - (2 * t - 1).abs() * 2).abs();
      // pressure rises then falls, like a real pen stroke
      item.addPoint(Offset(x, y), 0.3 + 0.7 * (1 - (2 * t - 1).abs()));
    }
    paintItem(canvas, item);
  }

  @override
  bool shouldRepaint(covariant _StrokePreview old) =>
      old.width != width || old.opacity != opacity || old.color != color || old.tool != tool;
}
