import 'package:flutter/material.dart';

import '../net/board_connection.dart';
import 'board_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _form = GlobalKey<FormState>();
  final _server = TextEditingController();
  final _port = TextEditingController(text: '5000');
  final _name = TextEditingController();
  final _room = TextEditingController();
  final _password = TextEditingController();
  bool _create = false;
  bool _busy = false;
  bool _showPassword = false;

  @override
  void dispose() {
    for (final c in [_server, _port, _name, _room, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final conn = await BoardConnection.open(
        host: _server.text.trim(),
        port: int.parse(_port.text.trim()),
        create: _create,
        name: _name.text.trim(),
        room: _room.text.trim(),
        password: _password.text,
      );
      if (!mounted) {
        conn.close();
        return;
      }
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => BoardScreen(conn: conn)));
    } catch (e) {
      if (mounted) {
        final msg = e is ConnectError ? e.message : 'Connection failed: $e';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _required(String? v) => (v == null || v.trim().isEmpty) ? 'Required' : null;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(Icons.gesture, size: 64, color: scheme.primary),
                    const SizedBox(height: 8),
                    Text('CollabBoard',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text('Draw together in real time',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 28),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('Join room'), icon: Icon(Icons.login)),
                        ButtonSegment(value: true, label: Text('Create room'), icon: Icon(Icons.add)),
                      ],
                      selected: {_create},
                      onSelectionChanged: (s) => setState(() => _create = s.first),
                    ),
                    const SizedBox(height: 20),
                    Row(children: [
                      Expanded(
                        child: TextFormField(
                          controller: _server,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: const InputDecoration(
                              labelText: 'Server address',
                              hintText: 'e.g. 192.168.0.15',
                              prefixIcon: Icon(Icons.dns_outlined),
                              border: OutlineInputBorder()),
                          validator: _required,
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 90,
                        child: TextFormField(
                          controller: _port,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Port', border: OutlineInputBorder()),
                          validator: (v) => int.tryParse(v ?? '') == null ? 'Invalid' : null,
                        ),
                      ),
                    ]),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _name,
                      textCapitalization: TextCapitalization.words,
                      maxLength: 24,
                      decoration: const InputDecoration(
                          labelText: 'Your name',
                          prefixIcon: Icon(Icons.person_outline),
                          border: OutlineInputBorder(),
                          counterText: ''),
                      validator: _required,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _room,
                      maxLength: 40,
                      autocorrect: false,
                      decoration: const InputDecoration(
                          labelText: 'Room name',
                          prefixIcon: Icon(Icons.meeting_room_outlined),
                          border: OutlineInputBorder(),
                          counterText: ''),
                      validator: _required,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      obscureText: !_showPassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      maxLength: 64,
                      decoration: InputDecoration(
                        labelText: _create ? 'Set a room password' : 'Room password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        border: const OutlineInputBorder(),
                        counterText: '',
                        helperText: _create ? 'At least 4 characters. Share it with your team.' : null,
                        suffixIcon: IconButton(
                          icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                          onPressed: () => setState(() => _showPassword = !_showPassword),
                        ),
                      ),
                      validator: (v) {
                        if (v == null || v.isEmpty) return 'Required';
                        if (_create && v.length < 4) return 'At least 4 characters';
                        return null;
                      },
                      onFieldSubmitted: (_) => _submit(),
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: _busy ? null : _submit,
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      icon: _busy
                          ? const SizedBox(
                              width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(_create ? Icons.add_circle_outline : Icons.arrow_forward),
                      label: Text(_create ? 'Create & enter room' : 'Join room'),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Room login, drawings and chat travel over TCP. '
                      'Live pointers and the laser travel over UDP.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
