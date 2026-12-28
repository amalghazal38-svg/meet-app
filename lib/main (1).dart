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
  bool cam = true;
  bool ready = false;
  final waiting = <RTCIceCandidate>[];
}

class BoardPainter extends CustomPainter {
  final List<Map> items;
  BoardPainter(this.items);
  @override
  void paint(Canvas canvas, Size s) {
    for (final m in items) {
      final p = m['p'] as List;
      final a = Offset(p[0] * s.width, p[1] * s.height);
      final color = Color(m['c'] as int);
      if (m['x'] != null) {
        TextPainter(
          text: TextSpan(text: m['x'], style: TextStyle(color: color, fontSize: s.width * 0.06)),
          textDirection: TextDirection.rtl,
        )
          ..layout(maxWidth: s.width)
          ..paint(canvas, a);
      } else {
        final pen = Paint()
          ..color = color
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(a, Offset(p[2] * s.width, p[3] * s.height), pen);
      }
    }
  }

  @override
  bool shouldRepaint(BoardPainter old) => old.items != items;
}

class Board extends StatefulWidget {
  final ValueNotifier<List<Map>> items;
  final void Function(Map) share;
  final String me;
  const Board(this.items, this.share, this.me, {super.key});
  @override
  State<Board> createState() => _BoardState();
}

class _BoardState extends State<Board> {
  String tool = 'pen', stroke = '';
  int color = 0xFFD32F2F;
  Offset last = Offset.zero;
  final undone = <List<Map>>[];

  void apply(Map change) {
    widget.items.value = applyChange(widget.items.value, change);
    widget.share(change);
  }

  void add(List<double> p, [String? text]) {
    undone.clear();
    apply({'add': {'id': stroke, 'c': color, 'p': p, if (text != null) 'x': text}});
  }

  void undo() {
    final mine = widget.items.value.where((m) => (m['id'] as String).startsWith(widget.me));
    if (mine.isEmpty) return;
    final id = mine.last['id'];
    undone.add(widget.items.value.where((m) => m['id'] == id).toList());
    apply({'del': id});
  }

  void redo() {
    if (undone.isEmpty) return;
    for (final m in undone.removeLast()) {
      apply({'add': m});
    }
  }

  String? moving;

  String? find(Offset at, Size size) {
    for (final m in widget.items.value.reversed) {
      final p = m['p'] as List;
      for (var i = 0; i < p.length; i += 2) {
        final d = Offset((p[i] - at.dx) * size.width, (p[i + 1] - at.dy) * size.height);
        if (d.distance < 30) return m['id'];
      }
    }
    return null;
  }

  void laser(Offset? at) {
    final id = '${widget.me}-laser';
    apply({'del': id});
    if (at != null) {
      apply({'add': {'id': id, 'c': 0xAAFF1744, 'p': [at.dx, at.dy], 'x': '●'}});
    }
  }

  void erase(Offset at, Size size) {
    final hit = <String>{};
    for (final m in widget.items.value) {
      final p = m['p'] as List;
      for (var i = 0; i < p.length; i += 2) {
        final d = Offset((p[i] - at.dx) * size.width, (p[i + 1] - at.dy) * size.height);
        if (d.distance < 20) hit.add(m['id']);
      }
    }
    for (final id in hit) {
      apply({'del': id});
    }
  }

  Future<void> tap(Offset at, Size size) async {
    if (tool == 'eraser') return erase(at, size);
    stroke = '${widget.me}-${randomId(6)}';
    if (tool == 'check') add([at.dx, at.dy], '✓');
    if (tool == 'text') {
      final input = TextEditingController();
      final text = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          content: TextField(controller: input, autofocus: true),
          actions: [TextButton(onPressed: () => Navigator.pop(c, input.text), child: const Text('اكتب'))],
        ),
      );
      if (mounted && text != null && text.trim().isNotEmpty) add([at.dx, at.dy], text.trim());
    }
  }

  Widget button(String id, IconData icon, String tip) => IconButton(
      tooltip: tip,
      isSelected: tool == id,
      color: tool == id ? Colors.teal : Colors.black54,
      onPressed: () => setState(() => tool = id),
      icon: Icon(icon));

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.grey,
        appBar: AppBar(title: const Text('السبورة')),
        body: Row(children: [
          Expanded(child: Center(
          child: AspectRatio(
            aspectRatio: 0.75,
            child: LayoutBuilder(builder: (_, box) {
              final size = Size(box.maxWidth, box.maxHeight);
              Offset point(Offset o) => Offset(o.dx / size.width, o.dy / size.height);
              return GestureDetector(
                onTapUp: (d) => tap(point(d.localPosition), size),
                onPanStart: (d) {
                  last = point(d.localPosition);
                  stroke = '${widget.me}-${randomId(6)}';
                  moving = tool == 'move' ? find(last, size) : null;
                },
                onPanEnd: (_) {
                  if (tool == 'laser') laser(null);
                },
                onPanUpdate: (d) {
                  final next = point(d.localPosition);
                  if (tool == 'pen') add([last.dx, last.dy, next.dx, next.dy]);
                  if (tool == 'eraser') erase(next, size);
                  if (tool == 'laser') laser(next);
                  if (moving != null) {
                    apply({'move': moving, 'dx': next.dx - last.dx, 'dy': next.dy - last.dy});
                  }
                  last = next;
                },
                child: ColoredBox(
                  color: Colors.white,
                  child: ValueListenableBuilder<List<Map>>(
                    valueListenable: widget.items,
                    builder: (_, list, __) => CustomPaint(size: Size.infinite, painter: BoardPainter(list)),
                  ),
                ),
              );
            }),
          ),
        ),),
          SafeArea(
            child: Container(
              width: 52,
              color: Colors.white,
              child: SingleChildScrollView(
                child: Column(children: [
              button('move', Icons.open_with, 'تحريك'),
              button('pen', Icons.edit, 'قلم'),
              button('eraser', Icons.cleaning_services, 'ممحاة'),
              button('text', Icons.text_fields, 'كتابة'),
              button('check', Icons.check, 'علامة صح'),
              button('laser', Icons.my_location, 'مؤشر'),
              IconButton(tooltip: 'تراجع', onPressed: undo, icon: const Icon(Icons.undo)),
              IconButton(tooltip: 'إعادة', onPressed: redo, icon: const Icon(Icons.redo)),
              IconButton(tooltip: 'مسح الكل', onPressed: () => apply({'clear': true}), icon: const Icon(Icons.delete)),
              for (final c in [0xFFD32F2F, 0xFF000000, 0xFF1565C0, 0xFF2E7D32])
                IconButton(
                  onPressed: () => setState(() => color = c),
                  icon: Icon(color == c ? Icons.check_circle : Icons.circle, color: Color(c)),
                ),
                ]),
              ),
            ),
          ),
        ]),
      );
}

List<Map> applyChange(List<Map> list, Map change) {
  if (change['add'] != null) return [...list, change['add'] as Map];
  if (change['del'] != null) return list.where((m) => m['id'] != change['del']).toList();
  if (change['move'] != null) {
    final dx = change['dx'] as num, dy = change['dy'] as num;
    return [
      for (final m in list)
        if (m['id'] == change['move'])
          {...m, 'p': [for (var i = 0; i < (m['p'] as List).length; i++) m['p'][i] + (i.isEven ? dx : dy)]}
        else
          m
    ];
  }
  return [];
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
  final lines = ValueNotifier<List<Map>>([]);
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
    void hello() => d.send(RTCDataChannelMessage('\u0002${cam ? 1 : 0}'));
    d.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) hello();
    };
    if (d.state == RTCDataChannelState.RTCDataChannelOpen) hello();
    d.onMessage = (m) {
      final t = m.text;
      if (t.startsWith('\u0002')) {
        if (mounted) setState(() => p.cam = t.endsWith('1'));
        return;
      }
      if (!t.startsWith('\u0001')) {
        messages.value = [...messages.value, '${p.name}: $t'];
        return;
      }
      lines.value = applyChange(lines.value, jsonDecode(t.substring(1)));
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
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Board(lines, (change) => broadcast('\u0001${jsonEncode(change)}'), me),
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
    if (!audio) broadcast('\u0002${cam ? 1 : 0}');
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

  Widget tile(RTCVideoRenderer v, String label, bool on, String name) => Stack(children: [
        Positioned.fill(
          child: on
              ? RTCVideoView(v)
              : Center(
                  child: CircleAvatar(
                    radius: 48,
                    child: Text(name.characters.first, style: const TextStyle(fontSize: 44)),
                  ),
                ),
        ),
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
              tile(local, 'أنا', cam, widget.name),
              for (final p in peers.values) tile(p.video, p.name, p.cam, p.name),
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
