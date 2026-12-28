import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

void main() => runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF00695C)),
      builder: (_, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const Home(),
    ));

String randomId(int n) {
  const c = 'abcdefghjkmnpqrstuvwxyz23456789';
  final r = Random.secure();
  return List.generate(n, (_) => c[r.nextInt(c.length)]).join();
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final name = TextEditingController();
  final code = TextEditingController();

  void open(String room) {
    if (name.text.trim().isEmpty || room.isEmpty) return;
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => Call(room, name.text.trim())));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('مكالماتي')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'اسمك')),
          TextField(controller: code, decoration: const InputDecoration(labelText: 'كود المكالمة')),
          const SizedBox(height: 24),
          FilledButton(onPressed: () => open(code.text.trim().toLowerCase()), child: const Text('ادخل المكالمة')),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: () => open(randomId(10)), child: const Text('مكالمة جديدة')),
        ]),
      );
}

class Peer {
  late RTCPeerConnection pc;
  final video = RTCVideoRenderer();
  RTCDataChannel? chat;
  String name = '';
  bool ready = false;
  final waiting = <RTCIceCandidate>[];
}

class BoardPainter extends CustomPainter {
  final List<List<double>> lines;
  BoardPainter(this.lines);
  @override
  void paint(Canvas canvas, Size s) {
    final pen = Paint()
      ..color = Colors.black
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (final l in lines) {
      canvas.drawLine(Offset(l[0] * s.width, l[1] * s.height),
          Offset(l[2] * s.width, l[3] * s.height), pen);
    }
  }

  @override
  bool shouldRepaint(BoardPainter old) => old.lines != lines;
}

class Call extends StatefulWidget {
  final String room, name;
  const Call(this.room, this.name, {super.key});
  @override
  State<Call> createState() => _CallState();
}

class _CallState extends State<Call> {
  final me = randomId(12);
  final local = RTCVideoRenderer();
  final peers = <String, Peer>{};
  final messages = ValueNotifier<List<String>>([]);
  final lines = ValueNotifier<List<List<double>>>([]);
  MediaStream? stream;
  MqttServerClient? mqtt;
  Future<void> queue = Future.value();
  bool mic = true, cam = true, closed = false;
  String status = 'جاري الاتصال...';
  String get topic => 'mkalmaty/v1/${widget.room}';

  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    try {
      await local.initialize();
      stream = await navigator.mediaDevices
          .getUserMedia({'audio': true, 'video': {'facingMode': 'user'}});
      local.srcObject = stream;
      final c = MqttServerClient('broker.emqx.io', me);
      c.logging(on: false);
      c.keepAlivePeriod = 30;
      c.autoReconnect = true;
      c.resubscribeOnAutoReconnect = true;
      c.connectionMessage = MqttConnectMessage()
          .withClientIdentifier(me)
          .startClean()
          .withWillTopic(topic)
          .withWillMessage(jsonEncode({'from': me, 'type': 'bye'}))
          .withWillQos(MqttQos.atLeastOnce);
      await c.connect();
      if (closed) return c.disconnect();
      mqtt = c;
      c.subscribe(topic, MqttQos.atLeastOnce);
      c.updates!.listen((list) {
        for (final m in list) {
          final p = m.payload as MqttPublishMessage;
          final text = utf8.decode(p.payload.message);
          queue = queue.then((_) => handle(jsonDecode(text))).catchError((e) {
            debugPrint('$e');
          });
        }
      });
      c.onSubscribed = (_) => send({'type': 'hello'});
      if (mounted) setState(() => status = '');
    } catch (e) {
      if (mounted) setState(() => status = 'تعذر الاتصال. راجع النت وإذن الكاميرا والمايك.\n$e');
    }
  }

  void send(Map<String, dynamic> data) {
    final b = MqttClientPayloadBuilder()
      ..addUTF8String(jsonEncode({'from': me, 'name': widget.name, ...data}));
    mqtt?.publishMessage(topic, MqttQos.atLeastOnce, b.payload!);
  }

  Future<Peer> create(String id, String name) async {
    final p = Peer()..name = name;
    await p.video.initialize();
    p.pc = await createPeerConnection({
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'}
      ],
      'sdpSemantics': 'unified-plan'
    });
    for (final t in stream!.getTracks()) {
      await p.pc.addTrack(t, stream!);
    }
    p.pc.onIceCandidate = (c) => send({'type': 'ice', 'to': id, 'ice': c.toMap()});
    p.pc.onTrack = (e) {
      if (e.streams.isNotEmpty && mounted) {
        setState(() => p.video.srcObject = e.streams.first);
      }
    };
    p.pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        remove(id);
        if (mounted) setState(() => status = 'الشبكة منعت الاتصال المباشر. جرّب واي فاي تاني.');
      }
    };
    p.pc.onDataChannel = (d) => listen(p, d);
    peers[id] = p;
    if (mounted) setState(() {});
    return p;
  }

  void listen(Peer p, RTCDataChannel d) {
    p.chat = d;
    d.onMessage = (m) {
      final t = m.text;
      if (!t.startsWith('\u0001')) {
        messages.value = [...messages.value, '${p.name}: $t'];
        return;
      }
      final data = jsonDecode(t.substring(1));
      lines.value = data is List
          ? [...lines.value, data.map<double>((n) => (n as num).toDouble()).toList()]
          : [];
    };
  }

  void broadcast(String t) {
    for (final p in peers.values) {
      if (p.chat?.state == RTCDataChannelState.RTCDataChannelOpen) {
        p.chat!.send(RTCDataChannelMessage(t));
      }
    }
  }

  void board() {
    Offset last = Offset.zero;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.grey,
          appBar: AppBar(title: const Text('السبورة'), actions: [
            IconButton(
              tooltip: 'امسح السبورة',
              icon: const Icon(Icons.delete),
              onPressed: () {
                lines.value = [];
                broadcast('\u0001{}');
              },
            ),
          ]),
          body: Center(
            child: AspectRatio(
              aspectRatio: 0.75,
              child: LayoutBuilder(builder: (_, box) {
                Offset point(Offset o) => Offset(o.dx / box.maxWidth, o.dy / box.maxHeight);
                return GestureDetector(
                  onPanStart: (d) => last = point(d.localPosition),
                  onPanUpdate: (d) {
                    final next = point(d.localPosition);
                    final l = [last.dx, last.dy, next.dx, next.dy];
                    last = next;
                    lines.value = [...lines.value, l];
                    broadcast('\u0001${jsonEncode(l)}');
                  },
                  child: ColoredBox(
                    color: Colors.white,
                    child: ValueListenableBuilder<List<List<double>>>(
                      valueListenable: lines,
                      builder: (_, list, __) => CustomPaint(size: Size.infinite, painter: BoardPainter(list)),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> handle(Map<String, dynamic> m) async {
    final id = m['from'] as String;
    if (closed || id == me || (m['to'] != null && m['to'] != me)) return;
    final type = m['type'];
    if (type == 'bye') return remove(id);
    if (type == 'hello') {
      if (peers.containsKey(id) || peers.length >= 3) return;
      final p = await create(id, m['name']);
      listen(p, await p.pc.createDataChannel('chat', RTCDataChannelInit()));
      final o = await p.pc.createOffer();
      await p.pc.setLocalDescription(o);
      send({'type': 'offer', 'to': id, 'sdp': o.sdp});
    } else if (type == 'offer') {
      final p = peers[id] ?? await create(id, m['name']);
      await p.pc.setRemoteDescription(RTCSessionDescription(m['sdp'], 'offer'));
      final a = await p.pc.createAnswer();
      await p.pc.setLocalDescription(a);
      send({'type': 'answer', 'to': id, 'sdp': a.sdp});
      await flush(p);
    } else if (type == 'answer' && peers[id] != null) {
      await peers[id]!.pc.setRemoteDescription(RTCSessionDescription(m['sdp'], 'answer'));
      await flush(peers[id]!);
    } else if (type == 'ice' && peers[id] != null) {
      final i = m['ice'];
      final c = RTCIceCandidate(i['candidate'], i['sdpMid'], i['sdpMLineIndex']);
      final p = peers[id]!;
      p.ready ? await p.pc.addCandidate(c) : p.waiting.add(c);
    }
  }

  Future<void> flush(Peer p) async {
    p.ready = true;
    for (final c in p.waiting) {
      await p.pc.addCandidate(c);
    }
    p.waiting.clear();
  }

  Future<void> remove(String id) async {
    final p = peers.remove(id);
    if (p == null) return;
    if (mounted) setState(() {});
    await p.pc.close();
    p.video.srcObject = null;
    await p.video.dispose();
  }

  void toggle(bool audio) {
    setState(() => audio ? mic = !mic : cam = !cam);
    for (final t in (audio ? stream?.getAudioTracks() : stream?.getVideoTracks()) ?? []) {
      t.enabled = audio ? mic : cam;
    }
  }

  void chat() {
    final input = TextEditingController();
    void submit() {
      final t = input.text.trim();
      if (t.isEmpty) return;
      broadcast(t);
      messages.value = [...messages.value, 'أنا: $t'];
      input.clear();
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
        child: SizedBox(
          height: 320,
          child: Column(children: [
            Expanded(
              child: ValueListenableBuilder<List<String>>(
                valueListenable: messages,
                builder: (_, list, __) => ListView(children: [for (final s in list) Text(s)]),
              ),
            ),
            TextField(
              controller: input,
              onSubmitted: (_) => submit(),
              decoration: InputDecoration(
                hintText: 'اكتب رسالة',
                suffixIcon: IconButton(onPressed: submit, icon: const Icon(Icons.send)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget tile(RTCVideoRenderer v, String label) => Stack(children: [
        Positioned.fill(child: RTCVideoView(v)),
        Positioned(bottom: 8, right: 8, child: Text(label, style: const TextStyle(color: Colors.white))),
      ]);

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black87,
        appBar: AppBar(title: SelectableText('الكود: ${widget.room}')),
        body: Column(children: [
          if (status.isNotEmpty) Text(status, style: const TextStyle(color: Colors.white)),
          Expanded(
            child: GridView.extent(maxCrossAxisExtent: 480, children: [
              tile(local, 'أنا'),
              for (final p in peers.values) tile(p.video, p.name),
            ]),
          ),
        ]),
        bottomNavigationBar: BottomAppBar(
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton(tooltip: 'المايك', onPressed: () => toggle(true), icon: Icon(mic ? Icons.mic : Icons.mic_off)),
            IconButton(tooltip: 'الكاميرا', onPressed: () => toggle(false), icon: Icon(cam ? Icons.videocam : Icons.videocam_off)),
            IconButton(tooltip: 'السبورة', onPressed: board, icon: const Icon(Icons.draw)),
            IconButton(tooltip: 'الشات', onPressed: chat, icon: const Icon(Icons.chat)),
            IconButton(tooltip: 'خروج', color: Colors.red, onPressed: () => Navigator.pop(context), icon: const Icon(Icons.call_end)),
          ]),
        ),
      );

  @override
  void dispose() {
    closed = true;
    send({'type': 'bye'});
    mqtt?.disconnect();
    for (final id in peers.keys.toList()) {
      remove(id);
    }
    stream?.getTracks().forEach((t) => t.stop());
    stream?.dispose();
    local.srcObject = null;
    local.dispose();
    super.dispose();
  }
}
