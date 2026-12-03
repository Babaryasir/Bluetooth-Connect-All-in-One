import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BluetoothConnectApp());
}

class BluetoothConnectApp extends StatelessWidget {
  const BluetoothConnectApp({super.key});

  @override
  Widget build(BuildContext context) {
    const navy = Color(0xFF071426);
    const panel = Color(0xFF10243D);
    const cyan = Color(0xFF27D7E8);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Bluetooth Connect',
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: navy,
        colorScheme: ColorScheme.fromSeed(
          seedColor: cyan,
          brightness: Brightness.dark,
          surface: panel,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: navy,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class ChatMessage {
  ChatMessage(this.text, this.mine, {this.file = false});
  final String text;
  final bool mine;
  final bool file;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final Nearby _nearby = Nearby();
  final TextEditingController _nameController =
      TextEditingController(text: 'My Phone');
  final TextEditingController _messageController = TextEditingController();
  final AudioRecorder _recorder = AudioRecorder();
  final List<String> _devices = [];
  final List<ChatMessage> _messages = [];
  final Map<String, String> _endpointNames = {};
  final Set<String> _connected = {};
  final Uuid _uuid = const Uuid();

  int _tab = 0;
  bool _discovering = false;
  bool _advertising = false;
  bool _recording = false;
  String _status = 'Not connected';
  String? _recordingPath;

  final Strategy _strategy = Strategy.P2P_CLUSTER;

  @override
  void dispose() {
    _nameController.dispose();
    _messageController.dispose();
    _recorder.dispose();
    _nearby.stopAllEndpoints();
    super.dispose();
  }

  Future<void> _permissions() async {
    if (!Platform.isAndroid) return;
    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.bluetoothAdvertise,
      Permission.locationWhenInUse,
      Permission.nearbyWifiDevices,
      Permission.microphone,
    ].request();
  }

  Future<void> _startDiscovery() async {
    await _permissions();
    try {
      await _nearby.startDiscovery(
        _nameController.text.trim().isEmpty ? 'Android Phone' : _nameController.text.trim(),
        _strategy,
        onEndpointFound: (id, name, serviceId) {
          if (!mounted) return;
          setState(() {
            if (!_devices.contains(id)) _devices.add(id);
            _endpointNames[id] = name;
            _status = 'Device found: $name';
          });
        },
        onEndpointLost: (id) {
          if (!mounted) return;
          setState(() => _devices.remove(id));
        },
      );
      if (mounted) setState(() {
        _discovering = true;
        _status = 'Searching for nearby devices…';
      });
    } catch (e) {
      _show('Discovery error: $e');
    }
  }

  Future<void> _startAdvertising() async {
    await _permissions();
    try {
      await _nearby.startAdvertising(
        _nameController.text.trim().isEmpty ? 'Android Phone' : _nameController.text.trim(),
        _strategy,
        onConnectionInitiated: (id, info) {
          _endpointNames[id] = info.endpointName;
          _nearby.acceptConnection(
            id,
            onPayLoadRecieved: (endpointId, payload) async {
              await _handlePayload(endpointId, payload);
            },
            onPayloadTransferUpdate: (endpointId, update) {
              if (update.status == PayloadStatus.SUCCESS) {
                if (mounted) setState(() => _status = 'Transfer completed');
              }
            },
          );
        },
        onConnectionResult: (id, status) {
          if (!mounted) return;
          setState(() {
            if (status == Status.CONNECTED) {
              _connected.add(id);
              _status = 'Connected to ${_endpointNames[id] ?? id}';
            } else {
              _status = 'Connection failed';
            }
          });
        },
        onDisconnected: (id) {
          if (!mounted) return;
          setState(() {
            _connected.remove(id);
            _status = 'Device disconnected';
          });
        },
      );
      if (mounted) setState(() {
        _advertising = true;
        _status = 'Your phone is visible to nearby devices';
      });
    } catch (e) {
      _show('Advertising error: $e');
    }
  }

  Future<void> _connect(String id) async {
    try {
      await _nearby.requestConnection(
        _nameController.text.trim().isEmpty ? 'Android Phone' : _nameController.text.trim(),
        id,
        onConnectionInitiated: (endpointId, info) {
          _endpointNames[endpointId] = info.endpointName;
          _nearby.acceptConnection(
            endpointId,
            onPayLoadRecieved: (receivedId, payload) async {
              await _handlePayload(receivedId, payload);
            },
            onPayloadTransferUpdate: (receivedId, update) {
              if (update.status == PayloadStatus.SUCCESS && mounted) {
                setState(() => _status = 'Transfer completed');
              }
            },
          );
        },
        onConnectionResult: (endpointId, status) {
          if (!mounted) return;
          setState(() {
            if (status == Status.CONNECTED) {
              _connected.add(endpointId);
              _status = 'Connected to ${_endpointNames[endpointId] ?? endpointId}';
            } else {
              _status = 'Connection failed';
            }
          });
        },
        onDisconnected: (endpointId) {
          if (!mounted) return;
          setState(() {
            _connected.remove(endpointId);
            _status = 'Device disconnected';
          });
        },
      );
    } catch (e) {
      _show('Connection error: $e');
    }
  }

  Future<void> _handlePayload(String endpointId, Payload payload) async {
    if (payload.type == PayloadType.BYTES && payload.bytes != null) {
      final decoded = utf8.decode(payload.bytes!, allowMalformed: true);
      try {
        final data = jsonDecode(decoded);
        final type = data is Map ? data['type'] : null;
        final value = data is Map ? data['value']?.toString() ?? '' : decoded;
        if (mounted) {
          setState(() {
            _messages.add(ChatMessage(
              type == 'file' ? 'Received file: $value' :
              type == 'voice' ? 'Received voice note: $value' : value,
              false,
              file: type == 'file' || type == 'voice',
            ));
          });
        }
      } catch (_) {
        if (mounted) setState(() => _messages.add(ChatMessage(decoded, false)));
      }
    } else if (payload.type == PayloadType.FILE && payload.uri != null) {
      if (mounted) {
        setState(() => _messages.add(ChatMessage('Incoming file received', false, file: true)));
      }
    }
  }

  Future<void> _sendText() async {
    final text = _messageController.text.trim();
    if (text.isEmpty || _connected.isEmpty) {
      _show(_connected.isEmpty ? 'Connect to a device first' : 'Write a message');
      return;
    }
    final bytes = utf8.encode(jsonEncode({'type': 'text', 'value': text}));
    try {
      for (final id in _connected) {
        await _nearby.sendBytesPayload(id, bytes);
      }
      setState(() {
        _messages.add(ChatMessage(text, true));
        _messageController.clear();
      });
    } catch (e) {
      _show('Message failed: $e');
    }
  }

  Future<void> _sendFile() async {
    if (_connected.isEmpty) {
      _show('Connect to a device first');
      return;
    }
    final result = await FilePicker.platform.pickFiles();
    if (result == null || result.files.single.path == null) return;
    final path = result.files.single.path!;
    try {
      for (final id in _connected) {
        await _nearby.sendFilePayload(id, path);
      }
      if (mounted) setState(() => _messages.add(
        ChatMessage('Sent: ${result.files.single.name}', true, file: true),
      ));
    } catch (e) {
      _show('File transfer failed: $e');
    }
  }

  Future<void> _startVoice() async {
    if (_connected.isEmpty) {
      _show('Connect to a device first');
      return;
    }
    await _permissions();
    if (!await _recorder.hasPermission()) {
      _show('Microphone permission is required');
      return;
    }
    final dir = await getTemporaryDirectory();
    _recordingPath = '${dir.path}/voice_${_uuid.v4()}.m4a';
    await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: _recordingPath!);
    if (mounted) setState(() => _recording = true);
  }

  Future<void> _stopVoice() async {
    final path = await _recorder.stop();
    if (mounted) setState(() => _recording = false);
    if (path == null || _connected.isEmpty) return;
    try {
      for (final id in _connected) {
        await _nearby.sendFilePayload(id, path);
        await _nearby.sendBytesPayload(
          id,
          utf8.encode(jsonEncode({'type': 'voice', 'value': 'Voice note'})),
        );
      }
      if (mounted) setState(() => _messages.add(ChatMessage('Voice note sent', true, file: true)));
    } catch (e) {
      _show('Voice note send failed: $e');
    }
  }

  Future<void> _stopNearby() async {
    await _nearby.stopDiscovery();
    await _nearby.stopAdvertising();
    await _nearby.stopAllEndpoints();
    if (mounted) setState(() {
      _discovering = false;
      _advertising = false;
      _connected.clear();
      _status = 'Disconnected';
    });
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _devicePage() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _hero('Connect nearby phones', 'Send messages and files without mobile data or internet.'),
        const SizedBox(height: 18),
        TextField(
          controller: _nameController,
          decoration: const InputDecoration(
            labelText: 'Your device name',
            prefixIcon: Icon(Icons.phone_android),
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: FilledButton.icon(
            onPressed: _discovering ? null : _startDiscovery,
            icon: const Icon(Icons.search),
            label: const Text('Find devices'),
          )),
          const SizedBox(width: 10),
          Expanded(child: OutlinedButton.icon(
            onPressed: _advertising ? null : _startAdvertising,
            icon: const Icon(Icons.wifi_tethering),
            label: const Text('Make visible'),
          )),
        ]),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _stopNearby,
          icon: const Icon(Icons.stop_circle_outlined),
          label: const Text('Stop / Disconnect'),
        ),
        const SizedBox(height: 16),
        _statusCard(),
        const SizedBox(height: 16),
        Text('Nearby devices', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        if (_devices.isEmpty)
          const Padding(
            padding: EdgeInsets.all(22),
            child: Center(child: Text('No devices found yet. On the other phone, tap Make visible.')),
          ),
        ..._devices.map((id) => Card(
          child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.phone_android)),
            title: Text(_endpointNames[id] ?? 'Nearby device'),
            subtitle: Text(id),
            trailing: FilledButton(
              onPressed: _connected.contains(id) ? null : () => _connect(id),
              child: Text(_connected.contains(id) ? 'Connected' : 'Connect'),
            ),
          ),
        )),
        const SizedBox(height: 8),
        Text('Connected: ${_connected.length}', style: const TextStyle(color: Colors.cyanAccent)),
      ],
    );
  }

  Widget _chatPage() {
    return Column(children: [
      Expanded(
        child: _messages.isEmpty
            ? const Center(child: Text('Your offline conversation will appear here'))
            : ListView.builder(
                padding: const EdgeInsets.all(14),
                itemCount: _messages.length,
                itemBuilder: (context, index) {
                  final m = _messages[index];
                  return Align(
                    alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 300),
                      margin: const EdgeInsets.symmetric(vertical: 5),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: m.mine ? const Color(0xFF075B70) : const Color(0xFF19334F),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (m.file) const Padding(
                          padding: EdgeInsets.only(right: 8),
                          child: Icon(Icons.insert_drive_file, size: 18),
                        ),
                        Flexible(child: Text(m.text)),
                      ]),
                    ),
                  );
                },
              ),
      ),
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Row(children: [
            IconButton(onPressed: _sendFile, icon: const Icon(Icons.attach_file)),
            Expanded(child: TextField(
              controller: _messageController,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendText(),
              decoration: const InputDecoration(
                hintText: 'Write a message…',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            )),
            IconButton(onPressed: _sendText, icon: const Icon(Icons.send, color: Colors.cyanAccent)),
          ]),
        ),
      ),
    ]);
  }

  Widget _filesPage() {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        _hero('Share files & voice notes', 'Connect to another phone first.'),
        const SizedBox(height: 20),
        Card(child: ListTile(
          leading: const Icon(Icons.folder_open, color: Colors.cyanAccent, size: 32),
          title: const Text('Send a file'),
          subtitle: const Text('Photos, videos, documents and other files'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _sendFile,
        )),
        Card(child: ListTile(
          leading: Icon(_recording ? Icons.stop_circle : Icons.mic, color: Colors.cyanAccent, size: 32),
          title: Text(_recording ? 'Stop and send voice note' : 'Record voice note'),
          subtitle: Text(_recording ? 'Recording… tap to finish' : 'Record audio and send it'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _recording ? _stopVoice : _startVoice,
        )),
        const SizedBox(height: 18),
        const Text('Note: voice notes are sent as audio files. This is not live walkie-talkie streaming.'),
      ],
    );
  }

  Widget _settingsPage() {
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        _hero('Settings', 'Bluetooth Connect – All in One'),
        const SizedBox(height: 12),
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: const Text('Connection method'),
          subtitle: const Text('Nearby Connections uses available offline transports such as Bluetooth and peer-to-peer Wi-Fi.'),
        ),
        ListTile(
          leading: const Icon(Icons.shield_outlined),
          title: const Text('Permissions'),
          subtitle: const Text('Bluetooth, nearby devices, location (on some Android versions), storage and microphone permissions may be requested.'),
        ),
        const Divider(),
        const Text('Developed by Muhammad Yasir Babar'),
      ],
    );
  }

  Widget _hero(String title, String subtitle) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0xFF123B60), Color(0xFF087E91)]),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Text(subtitle, style: const TextStyle(color: Colors.white70)),
      ]),
    );
  }

  Widget _statusCard() {
    return Card(
      color: const Color(0xFF102C43),
      child: ListTile(
        leading: Icon(_connected.isNotEmpty ? Icons.bluetooth_connected : Icons.bluetooth_searching,
            color: Colors.cyanAccent),
        title: const Text('Connection status'),
        subtitle: Text(_status),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_devicePage(), _chatPage(), _filesPage(), _settingsPage()];
    return Scaffold(
      appBar: AppBar(
        title: const Row(children: [
          Icon(Icons.bluetooth, color: Colors.cyanAccent),
          SizedBox(width: 9),
          Text('Bluetooth Connect', style: TextStyle(fontWeight: FontWeight.bold)),
        ]),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(child: Text('${_connected.length} online',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 12))),
          ),
        ],
      ),
      body: pages[_tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (value) => setState(() => _tab = value),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.bluetooth_searching), label: 'Connect'),
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), label: 'Chat'),
          NavigationDestination(icon: Icon(Icons.folder_copy_outlined), label: 'Files'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
        ],
      ),
    );
  }
}
