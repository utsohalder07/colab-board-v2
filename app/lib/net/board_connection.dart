import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset;

/// Live counters shown in the "Network" panel.
class NetStats {
  int tcpSent = 0, tcpRecv = 0;
  int udpSent = 0, udpRecv = 0, udpDropped = 0, udpLate = 0;
  int? rttMs;
}

class ConnectError implements Exception {
  ConnectError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Talks to the Python server.
///
///  * TCP socket  – JSON messages, one per line. Reliable and ordered, so it carries
///    room login, every drawing operation, chat and the participants list.
///  * UDP socket  – one JSON datagram per packet, 20 per second. Carries the live
///    pointer / laser position. Lost packets are simply replaced by the next one.
class BoardConnection {
  BoardConnection._(this._tcp);

  final Socket _tcp;
  late final StreamSubscription<String> _lines;
  final _welcome = Completer<Map<String, dynamic>>();
  // Not a broadcast controller: it buffers events until the board screen listens.
  final _events = StreamController<Map<String, dynamic>>();
  final stats = NetStats();
  final _rand = math.Random();

  late final Map<String, dynamic> welcome;
  late final int id;
  late final String token;
  late final int _udpPort;
  late final InternetAddress _serverAddr;
  RawDatagramSocket? _udp;
  Timer? _udpTimer, _pingTimer;
  bool _closed = false;

  /// Simulated packet loss for UDP, 0.0 – 0.9 (demo slider).
  double loss = 0;

  /// Our pointer, read by the UDP timer. flag: 0 idle, 1 drawing, 2 laser.
  Offset? pointer;
  int pointerFlag = 0;

  int _udpSeq = 0, _lastRecvSeq = -1, _tick = 0;
  bool _wasActive = false;

  Stream<Map<String, dynamic>> get events => _events.stream;
  String get serverHost => _serverAddr.address;

  /// Connects, then creates or joins [room]. Throws [ConnectError] on failure.
  static Future<BoardConnection> open({
    required String host,
    required int port,
    required bool create,
    required String name,
    required String room,
    required String password,
  }) async {
    final Socket tcp;
    try {
      // TCP three-way handshake happens here.
      tcp = await Socket.connect(host, port, timeout: const Duration(seconds: 8));
    } on SocketException catch (e) {
      throw ConnectError('Cannot reach server $host:$port\n${e.osError?.message ?? e.message}');
    } catch (e) {
      throw ConnectError('Cannot reach server $host:$port\n$e');
    }
    tcp.setOption(SocketOption.tcpNoDelay, true); // send small messages immediately

    final c = BoardConnection._(tcp);
    // TCP is a byte stream: decode UTF-8 and split it into lines = messages.
    c._lines = const LineSplitter()
        .bind(utf8.decoder.bind(tcp))
        .listen(c._onLine, onDone: c._onTcpClosed, onError: (_) => c._onTcpClosed());

    c._sendTcp({
      'type': create ? 'create' : 'join',
      'name': name,
      'room': room,
      'password': password,
    });

    final Map<String, dynamic> first;
    try {
      first = await c._welcome.future.timeout(const Duration(seconds: 10));
    } catch (e) {
      await c.close();
      throw ConnectError(e is ConnectError ? e.message : 'Server did not answer');
    }
    if (first['type'] != 'welcome') {
      await c.close();
      throw ConnectError(first['msg']?.toString() ?? 'Could not enter room');
    }
    c.welcome = first;
    c.id = (first['id'] as num).toInt();
    c.token = first['token'] as String;
    c._udpPort = (first['udp_port'] as num).toInt();
    c._serverAddr = tcp.remoteAddress;
    await c._startUdp();
    c._pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      c.send({'type': 'ping', 't': DateTime.now().millisecondsSinceEpoch});
    });
    return c;
  }

  // ------------------------------------------------------------------ TCP
  void send(Map<String, dynamic> msg) => _sendTcp(msg);

  void _sendTcp(Map<String, dynamic> msg) {
    if (_closed) return;
    try {
      _tcp.add(utf8.encode('${jsonEncode(msg)}\n'));
      stats.tcpSent++;
    } catch (_) {
      _onTcpClosed();
    }
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(line) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    stats.tcpRecv++;
    if (!_welcome.isCompleted) {
      _welcome.complete(msg);
      return;
    }
    if (msg['type'] == 'pong') {
      final t = msg['t'];
      if (t is num) stats.rttMs = DateTime.now().millisecondsSinceEpoch - t.toInt();
      return;
    }
    if (!_events.isClosed) _events.add(msg);
  }

  void _onTcpClosed() {
    if (!_welcome.isCompleted) {
      _welcome.completeError(ConnectError('Connection closed by server'));
      return;
    }
    if (!_closed && !_events.isClosed) {
      _events.add({'type': 'disconnected'});
    }
    _closed = true;
  }

  // ------------------------------------------------------------------ UDP
  Future<void> _startUdp() async {
    final any = _serverAddr.type == InternetAddressType.IPv6
        ? InternetAddress.anyIPv6
        : InternetAddress.anyIPv4;
    final udp = await RawDatagramSocket.bind(any, 0); // any free local port
    _udp = udp;
    udp.listen((event) {
      if (event != RawSocketEvent.read) return;
      while (true) {
        final d = udp.receive();
        if (d == null) break;
        _onDatagram(d);
      }
    });
    _udpTimer = Timer.periodic(const Duration(milliseconds: 50), (_) => _udpTick());
  }

  void _udpTick() {
    _tick++;
    final active = pointerFlag != 0 && pointer != null;
    // 20 packets/s while drawing or using the laser. Otherwise a heartbeat
    // once per second, so the server knows our UDP address (works through NAT).
    if (active || _wasActive || _tick % 20 == 0) {
      final p = pointer;
      final packet = <String, dynamic>{
        'id': id,
        'token': token,
        'seq': ++_udpSeq,
        'f': active ? pointerFlag : 0,
        if (active && p != null) 'x': (p.dx * 10).roundToDouble() / 10,
        if (active && p != null) 'y': (p.dy * 10).roundToDouble() / 10,
      };
      if (_rand.nextDouble() < loss) {
        stats.udpDropped++; // simulated loss on the way out
      } else {
        try {
          _udp?.send(utf8.encode(jsonEncode(packet)), _serverAddr, _udpPort);
          stats.udpSent++;
        } catch (_) {}
      }
    }
    _wasActive = active;
  }

  void _onDatagram(Datagram d) {
    if (_rand.nextDouble() < loss) {
      stats.udpDropped++; // simulated loss on the way in
      return;
    }
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(utf8.decode(d.data)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final seq = (msg['seq'] as num?)?.toInt() ?? 0;
    if (seq <= _lastRecvSeq) {
      stats.udpLate++; // older than what we already showed: drop it
      return;
    }
    _lastRecvSeq = seq;
    stats.udpRecv++;
    if (!_events.isClosed) _events.add(msg);
  }

  // ------------------------------------------------------------------ close
  Future<void> close() async {
    _closed = true;
    _udpTimer?.cancel();
    _pingTimer?.cancel();
    _udp?.close();
    try {
      await _lines.cancel();
    } catch (_) {}
    try {
      // Sends FIN, so the server sees us leave right away.
      await _tcp.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
    _tcp.destroy();
    // Not awaited: a stream nobody listens to never reports "done".
    if (!_events.isClosed) _events.close();
  }
}
