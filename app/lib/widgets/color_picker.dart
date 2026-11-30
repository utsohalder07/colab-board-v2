import 'package:flutter/material.dart';

import '../models.dart';

/// Bottom sheet with a color grid and a custom HSB picker. Returns ARGB or null.
Future<int?> showColorPicker(BuildContext context, int current) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ColorPickerSheet(initial: current),
  );
}

class _ColorPickerSheet extends StatefulWidget {
  const _ColorPickerSheet({required this.initial});
  final int initial;

  @override
  State<_ColorPickerSheet> createState() => _ColorPickerSheetState();
}

class _ColorPickerSheetState extends State<_ColorPickerSheet> {
  late double h, s, v;
  bool custom = false;

  @override
  void initState() {
    super.initState();
    final hsv = argbToHsv(widget.initial);
    h = hsv[0];
    s = hsv[1];
    v = hsv[2];
  }

  int get current => hsvToArgb(h, s, v);

  Widget _slider(String label, double value, double max, ValueChanged<double> onChanged, List<Color> track) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(width: 82, child: Text(label)),
        Expanded(
          child: Stack(alignment: Alignment.center, children: [
            Container(
              height: 10,
              margin: const EdgeInsets.symmetric(horizontal: 22),
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(5), gradient: LinearGradient(colors: track)),
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                  activeTrackColor: Colors.transparent, inactiveTrackColor: Colors.transparent),
              child: Slider(value: value, max: max, onChanged: (x) => setState(() => onChanged(x))),
            ),
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Text('Colors', style: Theme.of(context).textTheme.titleLarge),
              const Spacer(),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                    color: Color(current), shape: BoxShape.circle, border: Border.all(color: Colors.black26)),
              ),
              const SizedBox(width: 8),
              Text(hexOf(current), style: const TextStyle(fontFamily: 'monospace')),
            ]),
            const SizedBox(height: 12),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Grid')),
                ButtonSegment(value: true, label: Text('Custom')),
              ],
              selected: {custom},
              onSelectionChanged: (x) => setState(() => custom = x.first),
            ),
            const SizedBox(height: 16),
            if (!custom)
              GridView.count(
                crossAxisCount: 6,
                shrinkWrap: true,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final c in kPaletteColors)
                    GestureDetector(
                      onTap: () => Navigator.pop(context, c),
                      child: Container(
                        decoration: BoxDecoration(
                          color: Color(c),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: c == widget.initial ? Colors.blue : Colors.black12,
                              width: c == widget.initial ? 3 : 1),
                        ),
                      ),
                    ),
                ],
              )
            else ...[
              _slider('Hue', h, 359.9, (x) => h = x, [
                for (var i = 0; i <= 6; i++) Color(hsvToArgb((i * 60.0).clamp(0, 359.9).toDouble(), 1, 1)),
              ]),
              _slider('Saturation', s, 1, (x) => s = x,
                  [Color(hsvToArgb(h, 0, v)), Color(hsvToArgb(h, 1, v))]),
              _slider('Brightness', v, 1, (x) => v = x,
                  [Colors.black, Color(hsvToArgb(h, s, 1))]),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => Navigator.pop(context, current), child: const Text('Use this color')),
            ],
          ],
        ),
      ),
    );
  }
}
