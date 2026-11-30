import 'dart:async';

import 'package:flutter/material.dart';

import '../board/board_controller.dart';
import '../models.dart';

/// Right-side drawer: Participants, Chat and Network (TCP/UDP) tabs.
class SidePanel extends StatelessWidget {
  const SidePanel({super.key, required this.ctrl, this.initialTab = 0});
  final BoardController ctrl;
  final int initialTab;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      width: 340,
      child: SafeArea(
        child: DefaultTabController(
          key: ValueKey(initialTab),
          length: 3,
          initialIndex: initialTab,
          child: Column(children: [
            const TabBar(tabs: [
              Tab(icon: Icon(Icons.people_outline), text: 'People'),
              Tab(icon: Icon(Icons.chat_bubble_outline), text: 'Chat'),
              Tab(icon: Icon(Icons.network_check), text: 'Network'),
            ]),
            Expanded(
              child: AnimatedBuilder(
                animation: ctrl,
                builder: (_, __) => TabBarView(children: [
                  _PeopleTab(ctrl: ctrl),
                  _ChatTab(ctrl: ctrl),
                  _NetworkTab(ctrl: ctrl),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _PeopleTab extends StatelessWidget {
  const _PeopleTab({required this.ctrl});
  final BoardController ctrl;

  @override
  Widget build(BuildContext context) {
    final users = ctrl.users.values.toList();
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        ListTile(
          title: Text(ctrl.roomName, style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text('${users.length} participant${users.length == 1 ? '' : 's'}'),
          leading: const Icon(Icons.meeting_room_outlined),
        ),
        const Divider(),
        for (final u in users)
          ListTile(
            leading: CircleAvatar(
              backgroundColor: Color(u.color),
              foregroundColor: Colors.white,
              child: Text(u.name.isEmpty ? '?' : u.name.substring(0, 1).toUpperCase()),
            ),
            title: Text(u.id == ctrl.conn.id ? '${u.name} (you)' : u.name),
            trailing: u.id == ctrl.hostId
                ? const Chip(avatar: Icon(Icons.star, size: 16), label: Text('Host'))
                : null,
          ),
      ],
    );
  }
}

class _ChatTab extends StatefulWidget {
  const _ChatTab({required this.ctrl});
  final BoardController ctrl;

  @override
  State<_ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends State<_ChatTab> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send() {
    widget.ctrl.sendChat(_input.text);
    _input.clear();
  }

  @override
  Widget build(BuildContext context) {
    final msgs = widget.ctrl.chat;
    final scheme = Theme.of(context).colorScheme;
    // Keep the newest message visible.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
    return Column(children: [
      Expanded(
        child: msgs.isEmpty
            ? Center(child: Text('No messages yet', style: TextStyle(color: scheme.onSurfaceVariant)))
            : ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.all(12),
                itemCount: msgs.length,
                itemBuilder: (_, i) => _bubble(msgs[i], scheme),
              ),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.all(8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _input,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              decoration: const InputDecoration(
                  hintText: 'Message…', isDense: true, border: OutlineInputBorder()),
            ),
          ),
          IconButton(icon: const Icon(Icons.send), onPressed: _send),
        ]),
      ),
    ]);
  }

  Widget _bubble(ChatMessage m, ColorScheme scheme) {
    if (m.from.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Center(
          child: Text(m.text, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ),
      );
    }
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        constraints: const BoxConstraints(maxWidth: 240),
        decoration: BoxDecoration(
          color: m.mine ? scheme.primary : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (!m.mine)
            Text(m.from, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: scheme.primary)),
          Text(m.text, style: TextStyle(color: m.mine ? scheme.onPrimary : scheme.onSurface)),
        ]),
      ),
    );
  }
}

class _NetworkTab extends StatefulWidget {
  const _NetworkTab({required this.ctrl});
  final BoardController ctrl;

  @override
  State<_NetworkTab> createState() => _NetworkTabState();
}

class _NetworkTabState extends State<_NetworkTab> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(k)),
          Text(v, style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final conn = widget.ctrl.conn;
    final s = conn.stats;
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Server ${conn.serverHost}', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('TCP · reliable', style: TextStyle(fontWeight: FontWeight.bold)),
            const Text('Room login, strokes, shapes, erase, chat', style: TextStyle(fontSize: 12)),
            const Divider(),
            _row('Messages sent', '${s.tcpSent}'),
            _row('Messages received', '${s.tcpRecv}'),
            _row('Ping (round trip)', s.rttMs == null ? '–' : '${s.rttMs} ms'),
          ]),
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('UDP · fast, may lose packets', style: TextStyle(fontWeight: FontWeight.bold)),
            const Text('Live pointers and laser, 20 packets/second', style: TextStyle(fontSize: 12)),
            const Divider(),
            _row('Packets sent', '${s.udpSent}'),
            _row('Packets received', '${s.udpRecv}'),
            _row('Packets lost (simulated)', '${s.udpDropped}'),
            _row('Arrived late (ignored)', '${s.udpLate}'),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Text('Simulated UDP packet loss: ${(conn.loss * 100).round()}%',
          style: const TextStyle(fontWeight: FontWeight.bold)),
      Slider(
        value: conn.loss,
        max: 0.9,
        divisions: 9,
        label: '${(conn.loss * 100).round()}%',
        onChanged: (v) => setState(() => conn.loss = v),
      ),
      Text(
        'Try 50%: other people\'s laser and pointers get choppy (UDP), '
        'but every stroke still arrives perfectly (TCP).',
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
    ]);
  }
}
