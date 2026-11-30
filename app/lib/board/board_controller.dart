import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../models.dart';
import '../net/board_connection.dart';

/// Tells the canvas to repaint without rebuilding the rest of the UI.
class RepaintSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}

class TrailPoint {
  TrailPoint(this.p, this.t);
  final Offset p;
  final int t; // ms
}

/// Another user's live pointer (received over UDP).
class RemotePointer {
  RemotePointer(this.pos) : target = pos;
  Offset pos; // smoothed position that is drawn
  Offset target; // newest position from the network
  int flag = 0; // 1 drawing, 2 laser, 0 gone
  int last = 0;
  final trail = <TrailPoint>[];
}

enum _UndoType { add, remove, move }

class _UndoAction {
  _UndoAction(this.type, {this.items = const [], this.ids = const [], this.delta = Offset.zero});
  final _UndoType type;
  final List<BoardItem> items;
  final List<String> ids;
  final Offset delta;
}

int _now() => DateTime.now().millisecondsSinceEpoch;

class BoardController extends ChangeNotifier {
  BoardController(this.conn) {
    final w = conn.welcome;
    roomName = w['room'] as String? ?? '';
    hostId = (w['host_id'] as num?)?.toInt() ?? 0;
    background = w['background'] as String? ?? 'grid';
    for (final j in (w['items'] as List? ?? const [])) {
      final it = BoardItem.fromJson(Map<String, dynamic>.from(j as Map));
      items[it.id] = it;
    }
    _setUsers(w['users']);
    _sub = conn.events.listen(_onEvent);
    _flushTimer = Timer.periodic(const Duration(milliseconds: 40), (_) => _flushPoints());
  }

  final BoardConnection conn;
  late final StreamSubscription _sub;
  late final Timer _flushTimer;
  final repaint = RepaintSignal();
  final zoom = ValueNotifier<double>(1);
  final toasts = StreamController<String>.broadcast();

  // ----------------------------------------------------------- room state
  String roomName = '';
  int hostId = 0;
  String background = 'grid';
  final users = <int, Participant>{};
  final chat = <ChatMessage>[];
  int unreadChat = 0;
  bool chatOpen = false;
  bool connected = true;

  bool get isHost => hostId == conn.id;
  Participant? get me => users[conn.id];

  // ----------------------------------------------------------- board state
  final items = <String, BoardItem>{}; // insertion order = drawing order
  final liveIds = <String>{}; // strokes still being drawn (not in the cache)
  final floatingIds = <String>{}; // selection being dragged (not in the cache)
  int version = 0; // bumped whenever cached items change
  ui.Picture? cache;
  int cacheVersion = -1;

  // ----------------------------------------------------------- tool state
  ToolType tool = ToolType.pen;
  ToolType lastShape = ToolType.rect;
  final settings = defaultToolSettings();
  int color = 0xFF000000;
  final recentColors = <int>[0xFF000000, 0xFF2196F3, 0xFFD32F2F, 0xFF388E3C, 0xFFFFB300];
  int noteColor = kNoteColors.first;
  bool fillShapes = false;
  bool pencilOnly = false;

  // ----------------------------------------------------------- view
  double scale = 1;
  Offset offset = Offset.zero;

  Offset toWorld(Offset screen) => (screen - offset) / scale;

  void setView(double s, Offset o) {
    scale = s.clamp(0.2, 6.0).toDouble();
    offset = o;
    zoom.value = scale;
    repaint.fire();
  }

  void resetView() => setView(1, Offset.zero);

  // ----------------------------------------------------------- in-progress gestures
  ToolType? _active;
  BoardItem? _stroke;
  final _pending = <double>[];
  Offset _lastPt = Offset.zero;
  Offset _gestureStart = Offset.zero;
  BoardItem? draft; // shape preview
  List<BoardItem> _erased = [];
  List<Offset>? lassoPath;
  final selection = <String>{};
  bool _movingSelection = false;
  Offset dragDelta = Offset.zero;
  final myLaser = <TrailPoint>[];
  final remotePointers = <int, RemotePointer>{};

  final _undo = <_UndoAction>[];
  final _redo = <_UndoAction>[];
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  int _counter = 0;
  String _newId() => '${conn.id}-${++_counter}';

  void _changed() {
    version++;
    repaint.fire();
  }

  // ====================================================== tool selection
  void selectTool(ToolType t) {
    if (t.isShape) lastShape = t;
    if (t != ToolType.lasso) selection.clear();
    tool = t;
    notifyListeners();
    repaint.fire();
  }

  void setColor(int c) {
    color = c;
    recentColors.remove(c);
    recentColors.insert(0, c);
    if (recentColors.length > 5) recentColors.removeLast();
    // Picking a color while erasing/selecting switches back to the pen, like iPad.
    if (!tool.usesColor) tool = ToolType.pen;
    notifyListeners();
  }

  void setPencilOnly(bool v) {
    pencilOnly = v;
    notifyListeners();
  }

  void toolSettingsChanged() => notifyListeners();

  // ====================================================== pointer input
  void pointerDown(Offset screen, double pressure, {bool invertedStylus = false}) {
    final w = toWorld(screen);
    var t = tool;
    if (invertedStylus && t.isStroke) t = ToolType.eraser; // stylus "eraser end"
    _active = t;
    _gestureStart = w;

    if (t.isStroke) {
      _beginStroke(w, pressure, t);
    } else if (t.isShape) {
      final s = settings[t]!;
      draft = BoardItem(
          id: _newId(), kind: 'shape', uid: conn.id, shape: t.name, color: color,
          width: s.width, fill: fillShapes, x1: w.dx, y1: w.dy, x2: w.dx, y2: w.dy);
    } else if (t == ToolType.strokeEraser) {
      _erased = [];
      _eraseAt(w);
    } else if (t == ToolType.lasso) {
      final b = selectionBounds();
      if (b != null && b.inflate(16 / scale).contains(w)) {
        _movingSelection = true;
        dragDelta = Offset.zero;
        floatingIds
          ..clear()
          ..addAll(selection);
        version++;
      } else {
        selection.clear();
        lassoPath = [w];
        notifyListeners();
      }
    } else if (t == ToolType.laser) {
      _laser(w);
    }
    repaint.fire();
  }

  void pointerMove(Offset screen, double pressure) {
    final w = toWorld(screen);
    switch (_active) {
      case null:
        return;
      case ToolType.laser:
        _laser(w);
        break;
      case ToolType.strokeEraser:
        _eraseAt(w);
        break;
      case ToolType.lasso:
        if (_movingSelection) {
          dragDelta = w - _gestureStart;
        } else {
          lassoPath?.add(w);
        }
        break;
      default:
        if (_active!.isStroke) {
          _appendStroke(w, pressure);
        } else if (_active!.isShape && draft != null) {
          draft!
            ..x2 = w.dx
            ..y2 = w.dy;
        }
    }
    repaint.fire();
  }

  void pointerUp() {
    final t = _active;
    _active = null;
    conn.pointerFlag = 0;
    if (t == null) return;
    if (t.isStroke) {
      _endStroke();
    } else if (t.isShape) {
      final d = draft;
      draft = null;
      if (d != null && (Offset(d.x2, d.y2) - Offset(d.x1, d.y1)).distance * scale > 4) {
        _addItem(d);
        _pushUndo(_UndoAction(_UndoType.add, items: [d]));
      }
    } else if (t == ToolType.strokeEraser) {
      if (_erased.isNotEmpty) _pushUndo(_UndoAction(_UndoType.remove, items: _erased));
      _erased = [];
    } else if (t == ToolType.lasso) {
      if (_movingSelection) {
        _finishMove();
      } else {
        _finishLasso();
      }
    }
    repaint.fire();
    notifyListeners();
  }

  /// A second finger touched down: turn the current action into a pan/zoom.
  void cancelGesture() {
    final t = _active;
    _active = null;
    conn.pointerFlag = 0;
    if (t == null) return;
    if (t.isStroke && _stroke != null) {
      final s = _stroke!;
      _stroke = null;
      _pending.clear();
      items.remove(s.id);
      liveIds.remove(s.id);
      conn.send({'type': 'remove', 'ids': [s.id]});
    } else if (t.isShape) {
      draft = null;
    } else if (t == ToolType.lasso) {
      lassoPath = null;
      if (_movingSelection) {
        _movingSelection = false;
        floatingIds.clear();
        dragDelta = Offset.zero;
      }
    } else if (t == ToolType.strokeEraser && _erased.isNotEmpty) {
      _pushUndo(_UndoAction(_UndoType.remove, items: _erased));
      _erased = [];
    }
    _changed();
    notifyListeners();
  }

  // ----------------------------------------------------------- strokes
  void _beginStroke(Offset w, double pressure, ToolType t) {
    final s = settings[t]!;
    final item = BoardItem(
      id: _newId(),
      kind: 'stroke',
      uid: conn.id,
      tool: t.name,
      color: t == ToolType.eraser ? 0xFFFFFFFF : color,
      width: s.width,
      opacity: t == ToolType.eraser ? 1 : s.opacity,
    )..addPoint(w, pressure);
    items[item.id] = item;
    liveIds.add(item.id);
    _stroke = item;
    _lastPt = w;
    _pending.clear();
    // "live": the stroke is sent now and its points stream in while drawing.
    conn.send({'type': 'add', 'live': true, 'item': item.toJson()});
    conn.pointer = w;
    conn.pointerFlag = 1;
  }

  void _appendStroke(Offset w, double pressure) {
    final s = _stroke;
    if (s == null || (w - _lastPt).distance < 0.8 / scale) return;
    _lastPt = w;
    final n = s.pts.length;
    s.addPoint(w, pressure);
    _pending.addAll(s.pts.sublist(n));
    conn.pointer = w;
    if (_pending.length >= 90) _flushPoints();
  }

  /// Sends buffered points (every 40 ms) instead of one TCP message per point.
  void _flushPoints() {
    final s = _stroke;
    if (s == null || _pending.isEmpty) return;
    conn.send({'type': 'append', 'id': s.id, 'pts': List<double>.of(_pending)});
    _pending.clear();
  }

  void _endStroke() {
    final s = _stroke;
    if (s == null) return;
    _flushPoints();
    _stroke = null;
    conn.send({'type': 'end', 'id': s.id});
    liveIds.remove(s.id);
    _pushUndo(_UndoAction(_UndoType.add, items: [s]));
    _changed();
  }

  // ----------------------------------------------------------- other tools
  void _eraseAt(Offset w) {
    final r = settings[ToolType.strokeEraser]!.width / 2 / scale;
    final hit = <String>[];
    for (final it in items.values) {
      if (it.tool == 'eraser' && it.kind == 'stroke') continue;
      if (it.hitTest(w, r)) hit.add(it.id);
    }
    if (hit.isEmpty) return;
    for (final id in hit) {
      final it = items.remove(id);
      liveIds.remove(id);
      selection.remove(id);
      if (it != null) _erased.add(it);
    }
    conn.send({'type': 'remove', 'ids': hit});
    _changed();
  }

  void _laser(Offset w) {
    myLaser.add(TrailPoint(w, _now()));
    conn.pointer = w;
    conn.pointerFlag = 2;
  }

  void _finishLasso() {
    final path = lassoPath;
    lassoPath = null;
    if (path == null || path.length < 3) return;
    for (final it in items.values) {
      if (it.kind == 'stroke' && it.tool == 'eraser') continue;
      if (it.samplePoints().any((p) => pointInPolygon(p, path))) selection.add(it.id);
    }
  }

  void _finishMove() {
    _movingSelection = false;
    final d = dragDelta;
    final ids = floatingIds.where(items.containsKey).toList();
    floatingIds.clear();
    dragDelta = Offset.zero;
    if (ids.isNotEmpty && d.distance > 0.5) {
      for (final id in ids) {
        items[id]!.translate(d);
      }
      conn.send({'type': 'move', 'ids': ids, 'dx': d.dx, 'dy': d.dy});
      _pushUndo(_UndoAction(_UndoType.move, ids: ids, delta: d));
    }
    _changed();
  }

  Rect? selectionBounds() {
    Rect? r;
    for (final id in selection) {
      final it = items[id];
      if (it == null) continue;
      final b = it.bounds();
      r = r == null ? b : r.expandToInclude(b);
    }
    return r;
  }

  void deleteSelection() {
    final removed = [for (final id in selection) if (items[id] != null) items[id]!];
    if (removed.isEmpty) return;
    for (final it in removed) {
      items.remove(it.id);
    }
    conn.send({'type': 'remove', 'ids': [for (final it in removed) it.id]});
    _pushUndo(_UndoAction(_UndoType.remove, items: removed));
    selection.clear();
    _changed();
    notifyListeners();
  }

  void duplicateSelection() {
    final copies = <BoardItem>[];
    for (final id in selection) {
      final it = items[id];
      if (it == null) continue;
      final c = it.copy(newId: _newId())
        ..uid = conn.id
        ..translate(const Offset(24, 24));
      copies.add(c);
      _addItem(c);
    }
    if (copies.isEmpty) return;
    _pushUndo(_UndoAction(_UndoType.add, items: copies));
    selection
      ..clear()
      ..addAll(copies.map((c) => c.id));
    _changed();
    notifyListeners();
  }

  void clearSelection() {
    selection.clear();
    repaint.fire();
    notifyListeners();
  }

  void addText(Offset world, String text) {
    final it = BoardItem(
        id: _newId(), kind: 'text', uid: conn.id, color: color,
        width: settings[ToolType.text]!.width, x1: world.dx, y1: world.dy, text: text);
    _addItem(it);
    _pushUndo(_UndoAction(_UndoType.add, items: [it]));
    notifyListeners();
  }

  void addNote(Offset world, String text) {
    final it = BoardItem(
        id: _newId(), kind: 'note', uid: conn.id, color: noteColor,
        x1: world.dx, y1: world.dy, text: text);
    _addItem(it);
    _pushUndo(_UndoAction(_UndoType.add, items: [it]));
    notifyListeners();
  }

  void _addItem(BoardItem it) {
    items[it.id] = it;
    conn.send({'type': 'add', 'item': it.toJson()});
    _changed();
  }

  // ----------------------------------------------------------- undo / redo
  void _pushUndo(_UndoAction a) {
    _undo.add(a);
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
    notifyListeners();
  }

  void undo() {
    if (_undo.isEmpty) return;
    final a = _undo.removeLast();
    switch (a.type) {
      case _UndoType.add:
        _removeIds([for (final it in a.items) it.id]);
        break;
      case _UndoType.remove:
        _readd(a.items);
        break;
      case _UndoType.move:
        _moveIds(a.ids, -a.delta);
        break;
    }
    _redo.add(a);
    _changed();
    notifyListeners();
  }

  void redo() {
    if (_redo.isEmpty) return;
    final a = _redo.removeLast();
    switch (a.type) {
      case _UndoType.add:
        _readd(a.items);
        break;
      case _UndoType.remove:
        _removeIds([for (final it in a.items) it.id]);
        break;
      case _UndoType.move:
        _moveIds(a.ids, a.delta);
        break;
    }
    _undo.add(a);
    _changed();
    notifyListeners();
  }

  void _removeIds(List<String> ids) {
    final gone = ids.where((id) => items.remove(id) != null).toList();
    selection.removeAll(ids);
    if (gone.isNotEmpty) conn.send({'type': 'remove', 'ids': gone});
  }

  void _readd(List<BoardItem> list) {
    for (final it in list) {
      if (items.containsKey(it.id)) continue;
      final c = it.copy();
      items[c.id] = c;
      conn.send({'type': 'add', 'item': c.toJson()});
    }
  }

  void _moveIds(List<String> ids, Offset d) {
    final present = ids.where(items.containsKey).toList();
    for (final id in present) {
      items[id]!.translate(d);
    }
    if (present.isNotEmpty) conn.send({'type': 'move', 'ids': present, 'dx': d.dx, 'dy': d.dy});
  }

  // ----------------------------------------------------------- room actions
  void clearBoard() {
    if (!isHost) return;
    conn.send({'type': 'clear'});
    _clearLocal();
  }

  void _clearLocal() {
    items.clear();
    liveIds.clear();
    floatingIds.clear();
    selection.clear();
    _undo.clear();
    _redo.clear();
    _changed();
    notifyListeners();
  }

  void setBackground(String bg) {
    background = bg;
    conn.send({'type': 'background', 'background': bg});
    repaint.fire();
    notifyListeners();
  }

  void sendChat(String text) {
    final t = text.trim();
    if (t.isNotEmpty) conn.send({'type': 'chat', 'text': t});
  }

  void setChatOpen(bool open) {
    chatOpen = open;
    if (open) unreadChat = 0;
    notifyListeners();
  }

  // ----------------------------------------------------------- network events
  void _setUsers(dynamic list) {
    users.clear();
    for (final u in (list as List? ?? const [])) {
      final m = Map<String, dynamic>.from(u as Map);
      final id = (m['id'] as num).toInt();
      users[id] = Participant(id, m['name'] as String? ?? '?', (m['color'] as num?)?.toInt() ?? 0xFF2196F3);
    }
  }

  void _onEvent(Map<String, dynamic> m) {
    switch (m['type']) {
      case 'add':
        final added = BoardItem.fromJson(Map<String, dynamic>.from(m['item'] as Map));
        items[added.id] = added;
        if (m['live'] == true) {
          liveIds.add(added.id);
          repaint.fire();
        } else {
          _changed();
        }
        break;
      case 'append':
        final target = items[m['id']?.toString()];
        if (target == null) return;
        target.pts.addAll(((m['pts'] as List?) ?? const []).map((e) => (e as num).toDouble()));
        if (liveIds.contains(target.id)) {
          repaint.fire();
        } else {
          _changed();
        }
        break;
      case 'end':
        if (liveIds.remove(m['id']?.toString())) _changed();
        break;
      case 'remove':
        for (final id in (m['ids'] as List? ?? const [])) {
          items.remove(id.toString());
          liveIds.remove(id.toString());
          floatingIds.remove(id.toString());
          selection.remove(id.toString());
        }
        _changed();
        notifyListeners();
        break;
      case 'move':
        final d = Offset((m['dx'] as num).toDouble(), (m['dy'] as num).toDouble());
        for (final id in (m['ids'] as List? ?? const [])) {
          items[id.toString()]?.translate(d);
        }
        _changed();
        break;
      case 'clear':
        _clearLocal();
        toasts.add('${m['by']} cleared the board');
        break;
      case 'background':
        background = m['background'] as String? ?? background;
        repaint.fire();
        notifyListeners();
        break;
      case 'users':
        final wasHost = isHost;
        hostId = (m['host_id'] as num?)?.toInt() ?? hostId;
        _setUsers(m['users']);
        // Someone left mid-stroke: their stroke is finished as it is.
        final orphaned = liveIds.where((id) => !users.containsKey(items[id]?.uid)).toList();
        if (orphaned.isNotEmpty) {
          liveIds.removeAll(orphaned);
          _changed();
        }
        if (!wasHost && isHost) toasts.add('You are now the host');
        notifyListeners();
        break;
      case 'chat':
        final from = m['from'] as String? ?? '';
        final mine = (m['uid'] as num?)?.toInt() == conn.id;
        chat.add(ChatMessage(from, m['text'] as String? ?? '', mine: mine));
        if (!chatOpen && from.isNotEmpty && !mine) unreadChat++;
        notifyListeners();
        break;
      case 'error':
        toasts.add(m['msg']?.toString() ?? 'Error');
        break;
      case 'pointers':
        _onPointers(Map<String, dynamic>.from(m['p'] as Map? ?? const {}));
        break;
      case 'disconnected':
        connected = false;
        notifyListeners();
        break;
    }
  }

  void _onPointers(Map<String, dynamic> p) {
    final now = _now();
    final seen = <int>{};
    p.forEach((k, v) {
      final uid = int.tryParse(k) ?? -1;
      if (uid == conn.id || v is! List || v.length < 3) return;
      final pos = Offset((v[0] as num).toDouble(), (v[1] as num).toDouble());
      final rp = remotePointers.putIfAbsent(uid, () => RemotePointer(pos));
      rp
        ..target = pos
        ..flag = (v[2] as num).toInt()
        ..last = now;
      if (rp.flag == 2) rp.trail.add(TrailPoint(pos, now));
      seen.add(uid);
    });
    for (final e in remotePointers.entries) {
      if (!seen.contains(e.key)) e.value.flag = 0;
    }
  }

  /// Called every frame by the board screen: smooth pointers, fade laser trails.
  void tick() {
    final now = _now();
    var dirty = false;
    if (myLaser.isNotEmpty) {
      myLaser.removeWhere((t) => now - t.t > 700);
      dirty = true;
    }
    final gone = <int>[];
    remotePointers.forEach((uid, rp) {
      // Glide toward the newest position: hides network jitter and lost packets.
      rp.pos = rp.pos + (rp.target - rp.pos) * 0.35;
      rp.trail.removeWhere((t) => now - t.t > 700);
      if (now - rp.last > 600) rp.flag = 0;
      if (rp.flag == 0 && rp.trail.isEmpty) gone.add(uid);
      dirty = true;
    });
    for (final uid in gone) {
      remotePointers.remove(uid);
    }
    if (dirty) repaint.fire();
  }

  @override
  void dispose() {
    _flushTimer.cancel();
    _sub.cancel();
    toasts.close();
    cache?.dispose();
    conn.close();
    repaint.dispose();
    zoom.dispose();
    super.dispose();
  }
}
