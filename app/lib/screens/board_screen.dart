import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../board/board_controller.dart';
import '../board/board_painter.dart';
import '../models.dart';
import '../net/board_connection.dart';
import '../widgets/side_panel.dart';
import '../widgets/tool_bar.dart';

class BoardScreen extends StatefulWidget {
  const BoardScreen({super.key, required this.conn});
  final BoardConnection conn;

  @override
  State<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends State<BoardScreen> with SingleTickerProviderStateMixin {
  late final BoardController ctrl;
  late final Ticker _ticker;
  late final StreamSubscription<String> _toastSub;
  final _scaffold = GlobalKey<ScaffoldState>();
  int _panelTab = 0;
  bool _disconnectShown = false;
  bool _pencilDetected = false;

  // ------------------------------------------------ pointer tracking
  int? _drawPtr;
  PointerDeviceKind _drawKind = PointerDeviceKind.touch;
  Offset _drawPos = Offset.zero;
  Offset? _tapStart;
  final _gesturePtrs = <int, Offset>{};
  double _gScale = 1, _gDist = 0;
  Offset _gFocalWorld = Offset.zero;

  @override
  void initState() {
    super.initState();
    ctrl = BoardController(widget.conn);
    ctrl.addListener(_onControllerChanged);
    _toastSub = ctrl.toasts.stream.listen(_toast);
    _ticker = createTicker((_) => ctrl.tick())..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _toastSub.cancel();
    ctrl.removeListener(_onControllerChanged);
    ctrl.dispose(); // also closes the TCP + UDP sockets
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  void _onControllerChanged() {
    if (!ctrl.connected && !_disconnectShown && mounted) {
      _disconnectShown = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.wifi_off),
          title: const Text('Connection lost'),
          content: const Text('The TCP connection to the server was closed.'),
          actions: [
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.pop(context);
              },
              child: const Text('Back to home'),
            ),
          ],
        ),
      );
    }
  }

  // ================================================== input
  bool _isStylus(PointerDeviceKind k) =>
      k == PointerDeviceKind.stylus || k == PointerDeviceKind.invertedStylus;

  double _pressure(PointerEvent e) {
    if (!_isStylus(e.kind)) return 1; // fingers/mouse have no real pressure
    final range = e.pressureMax - e.pressureMin;
    if (range <= 0) return 1;
    return ((e.pressure - e.pressureMin) / range).clamp(0.05, 1.0).toDouble();
  }

  void _onDown(PointerDownEvent e) {
    final stylus = _isStylus(e.kind);
    if (stylus && !_pencilDetected) {
      _pencilDetected = true;
      if (!ctrl.pencilOnly) {
        ctrl.setPencilOnly(true);
        _toast('Pencil detected: draw with the pencil, pan & zoom with fingers');
      }
    }
    final canDraw = ctrl.tool != ToolType.hand &&
        (!ctrl.pencilOnly || stylus || e.kind == PointerDeviceKind.mouse);

    if (canDraw && _drawPtr == null && _gesturePtrs.isEmpty) {
      _drawPtr = e.pointer;
      _drawKind = e.kind;
      _drawPos = e.localPosition;
      _tapStart = e.localPosition;
      ctrl.pointerDown(e.localPosition, _pressure(e),
          invertedStylus: e.kind == PointerDeviceKind.invertedStylus);
      return;
    }
    if (_drawPtr != null) {
      // Palm touching while the pencil draws: ignore it.
      if (_isStylus(_drawKind)) return;
      // Second finger while one finger draws: switch to pan / pinch-zoom.
      ctrl.cancelGesture();
      _gesturePtrs[_drawPtr!] = _drawPos;
      _drawPtr = null;
      _tapStart = null;
    }
    _gesturePtrs[e.pointer] = e.localPosition;
    _beginGesture();
  }

  void _onMove(PointerMoveEvent e) {
    if (e.pointer == _drawPtr) {
      _drawPos = e.localPosition;
      ctrl.pointerMove(e.localPosition, _pressure(e));
    } else if (_gesturePtrs.containsKey(e.pointer)) {
      _gesturePtrs[e.pointer] = e.localPosition;
      _updateGesture();
    }
  }

  void _onUp(PointerEvent e) {
    if (e.pointer == _drawPtr) {
      _drawPtr = null;
      ctrl.pointerUp();
      final t = ctrl.tool;
      final start = _tapStart;
      _tapStart = null;
      if (e is PointerUpEvent &&
          (t == ToolType.text || t == ToolType.note) &&
          start != null &&
          (e.localPosition - start).distance < 12) {
        _promptText(ctrl.toWorld(e.localPosition), t);
      }
    } else if (_gesturePtrs.remove(e.pointer) != null) {
      _beginGesture();
    }
  }

  Offset _focal() {
    var sum = Offset.zero;
    for (final p in _gesturePtrs.values) {
      sum += p;
    }
    return sum / _gesturePtrs.length.toDouble();
  }

  double _spread(Offset focal) {
    var d = 0.0;
    for (final p in _gesturePtrs.values) {
      d += (p - focal).distance;
    }
    return d / _gesturePtrs.length;
  }

  void _beginGesture() {
    if (_gesturePtrs.isEmpty) return;
    final f = _focal();
    _gScale = ctrl.scale;
    _gFocalWorld = ctrl.toWorld(f);
    _gDist = _gesturePtrs.length >= 2 ? _spread(f) : 0;
  }

  void _updateGesture() {
    if (_gesturePtrs.isEmpty) return;
    final f = _focal();
    var s = _gScale;
    if (_gesturePtrs.length >= 2 && _gDist > 0) s = _gScale * _spread(f) / _gDist;
    s = s.clamp(0.2, 6.0).toDouble();
    ctrl.setView(s, f - _gFocalWorld * s); // keep the point under the fingers fixed
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      // Mouse wheel / trackpad zoom (handy in emulators).
      final s = (ctrl.scale * math.exp(-e.scrollDelta.dy / 400)).clamp(0.2, 6.0).toDouble();
      final w = ctrl.toWorld(e.localPosition);
      ctrl.setView(s, e.localPosition - w * s);
    }
  }

  Future<void> _promptText(Offset world, ToolType t) async {
    final input = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t == ToolType.note ? 'Sticky note' : 'Add text'),
        content: TextField(
          controller: input,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          maxLength: 500,
          decoration: const InputDecoration(hintText: 'Type here…', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, input.text), child: const Text('Add')),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty) return;
    if (t == ToolType.note) {
      ctrl.addNote(world, text.trim());
    } else {
      ctrl.addText(world, text.trim());
    }
  }

  // ================================================== menus
  void _openPanel(int tab) {
    setState(() => _panelTab = tab);
    _scaffold.currentState?.openEndDrawer();
  }

  Future<void> _chooseBackground() async {
    const options = {
      'blank': ('Blank', Icons.crop_portrait),
      'grid': ('Grid', Icons.grid_4x4),
      'dots': ('Dots', Icons.more_horiz),
      'lined': ('Lined paper', Icons.notes),
      'dark': ('Chalkboard', Icons.dark_mode_outlined),
    };
    final bg = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final e in options.entries)
            ListTile(
              leading: Icon(e.value.$2),
              title: Text(e.value.$1),
              trailing: ctrl.background == e.key ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, e.key),
            ),
        ]),
      ),
    );
    if (bg != null) ctrl.setBackground(bg);
  }

  void _roomInfo() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.meeting_room_outlined),
        title: Text(ctrl.roomName),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Server: ${widget.conn.serverHost}'),
          Text('Participants: ${ctrl.users.length}'),
          Text('Host: ${ctrl.users[ctrl.hostId]?.name ?? '-'}'),
          const SizedBox(height: 12),
          const Text('To invite someone, share the server address, room name and password.'),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(
                  text: 'Join my CollabBoard!\nServer: ${widget.conn.serverHost}\nRoom: ${ctrl.roomName}'));
              Navigator.pop(ctx);
              _toast('Invite copied (add the password yourself)');
            },
            child: const Text('Copy invite'),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear the board?'),
        content: const Text('This erases everything for all participants.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok == true) ctrl.clearBoard();
  }

  Future<void> _confirmLeave() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave room?'),
        content: const Text('The board stays in the room for others.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Leave')),
        ],
      ),
    );
    if (ok == true && mounted) Navigator.pop(context);
  }

  // ================================================== build
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        return Scaffold(
          key: _scaffold,
          appBar: _appBar(),
          endDrawer: SidePanel(ctrl: ctrl, initialTab: _panelTab),
          onEndDrawerChanged: (open) => ctrl.setChatOpen(open),
          body: Stack(children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _onDown,
                onPointerMove: _onMove,
                onPointerUp: _onUp,
                onPointerCancel: _onUp,
                onPointerSignal: _onSignal,
                child: RepaintBoundary(
                  child: CustomPaint(painter: BoardPainter(ctrl), size: Size.infinite),
                ),
              ),
            ),
            Positioned(top: 10, left: 10, child: _zoomChip()),
            if (ctrl.selection.isNotEmpty && ctrl.tool == ToolType.lasso)
              Positioned(top: 10, left: 0, right: 0, child: Center(child: _selectionBar())),
            Positioned(left: 0, right: 0, bottom: 0, child: SafeArea(child: ToolBar(ctrl: ctrl))),
          ]),
        );
      },
    );
  }

  PreferredSizeWidget _appBar() {
    return AppBar(
      leading: IconButton(icon: const Icon(Icons.logout), tooltip: 'Leave', onPressed: _confirmLeave),
      titleSpacing: 0,
      title: InkWell(
        onTap: _roomInfo,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(ctrl.roomName, overflow: TextOverflow.ellipsis),
          Text('${ctrl.users.length} in room${ctrl.isHost ? ' · you are host' : ''}',
              style: Theme.of(context).textTheme.bodySmall),
        ]),
      ),
      actions: [
        IconButton(icon: const Icon(Icons.undo), tooltip: 'Undo', onPressed: ctrl.canUndo ? ctrl.undo : null),
        IconButton(icon: const Icon(Icons.redo), tooltip: 'Redo', onPressed: ctrl.canRedo ? ctrl.redo : null),
        IconButton(
          tooltip: 'Participants',
          onPressed: () => _openPanel(0),
          icon: Badge(label: Text('${ctrl.users.length}'), child: const Icon(Icons.people_outline)),
        ),
        IconButton(
          tooltip: 'Chat',
          onPressed: () => _openPanel(1),
          icon: Badge(
            isLabelVisible: ctrl.unreadChat > 0,
            label: Text('${ctrl.unreadChat}'),
            child: const Icon(Icons.chat_bubble_outline),
          ),
        ),
        PopupMenuButton<String>(
          onSelected: (v) {
            switch (v) {
              case 'bg':
                _chooseBackground();
                break;
              case 'pencil':
                ctrl.setPencilOnly(!ctrl.pencilOnly);
                break;
              case 'net':
                _openPanel(2);
                break;
              case 'zoom':
                ctrl.resetView();
                break;
              case 'info':
                _roomInfo();
                break;
              case 'clear':
                _confirmClear();
                break;
              case 'leave':
                _confirmLeave();
                break;
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'bg', child: ListTile(leading: Icon(Icons.wallpaper), title: Text('Background'))),
            CheckedPopupMenuItem(value: 'pencil', checked: ctrl.pencilOnly, child: const Text('Draw with pencil only')),
            const PopupMenuItem(value: 'net', child: ListTile(leading: Icon(Icons.network_check), title: Text('Network (TCP/UDP)'))),
            const PopupMenuItem(value: 'zoom', child: ListTile(leading: Icon(Icons.fit_screen), title: Text('Reset zoom'))),
            const PopupMenuItem(value: 'info', child: ListTile(leading: Icon(Icons.info_outline), title: Text('Room info & invite'))),
            PopupMenuItem(
              value: 'clear',
              enabled: ctrl.isHost,
              child: ListTile(
                leading: const Icon(Icons.delete_sweep_outlined),
                title: const Text('Clear board'),
                subtitle: ctrl.isHost ? null : const Text('Host only'),
              ),
            ),
            const PopupMenuItem(value: 'leave', child: ListTile(leading: Icon(Icons.logout), title: Text('Leave room'))),
          ],
        ),
      ],
    );
  }

  Widget _zoomChip() {
    return ValueListenableBuilder<double>(
      valueListenable: ctrl.zoom,
      builder: (_, z, __) => ActionChip(
        avatar: const Icon(Icons.zoom_in, size: 18),
        label: Text('${(z * 100).round()}%'),
        tooltip: 'Reset zoom',
        onPressed: ctrl.resetView,
      ),
    );
  }

  Widget _selectionBar() {
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text('${ctrl.selection.length} selected'),
          ),
          IconButton(icon: const Icon(Icons.copy_all_outlined), tooltip: 'Duplicate', onPressed: ctrl.duplicateSelection),
          IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Delete', onPressed: ctrl.deleteSelection),
          IconButton(icon: const Icon(Icons.close), tooltip: 'Deselect', onPressed: ctrl.clearSelection),
        ]),
      ),
    );
  }
}
