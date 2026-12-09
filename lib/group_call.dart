import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'api.dart';
import 'call_page.dart';
import 'glass.dart';
import 'native.dart';
import 'sounds.dart';
import 'util.dart';

/// Opens the community voice call (start it if you are allowed to, otherwise join the running one).
Future<void> openGroupCall(BuildContext context, {required bool start}) async {
  if (ActiveCall.busy) return;
  ActiveCall.busy = true;
  try {
    await Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => GroupCallPage(start: start)));
  } finally {
    ActiveCall.busy = false;
  }
}

class _PeerConn {
  final int userId;
  RTCPeerConnection pc;
  final List<RTCIceCandidate> pending = [];
  bool remoteSet = false;
  _PeerConn(this.userId, this.pc);
}

/// Audio-only mesh call: whoever joins later sends the offers to the people already inside.
class GroupCallPage extends StatefulWidget {
  final bool start;
  const GroupCallPage({super.key, required this.start});
  @override
  State<GroupCallPage> createState() => _GroupCallPageState();
}

class _GroupCallPageState extends State<GroupCallPage> {
  MediaStream? local;
  List<Map<String, dynamic>> iceServers = [];
  final Map<int, _PeerConn> peers = {};
  List<Map<String, dynamic>> people = [];
  Timer? pollTimer;
  Timer? clockTimer;
  int lastSignal = 0;
  int seconds = 0;
  bool muted = false;
  bool speaker = false;
  bool polling = false;
  bool finished = false;
  bool ready = false;
  String status = 'যুক্ত হচ্ছে...';

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    pollTimer?.cancel();
    clockTimer?.cancel();
    _closeAll();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final cfg = await Api.get('/api/calls/config');
      iceServers = ((cfg['ice_servers'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      local = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
        'video': false,
      });
      final res = await Api.post(widget.start ? '/api/group-call/start' : '/api/group-call/join');
      people = ((res['participants'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      await Native.startCallService('FAIRY TAIL কমিউনিটি', 'কমিউনিটি ভয়েস কল চলছে');
      await Native.setCallActive(true);
      ready = true;
      status = 'কলে আছো';
      Sfx.callConnect();
      clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => seconds++);
      });
      if (mounted) setState(() {});
      // I am the newcomer: offer to everybody who is already inside
      for (final person in people) {
        await _connectTo(asInt(person['user_id']), offer: true);
      }
      pollTimer = Timer.periodic(const Duration(milliseconds: 1000), (_) => _poll());
    } catch (e) {
      final msg = e is ApiException ? e.message : 'কলে যুক্ত হওয়া যায়নি। মাইক্রোফোন পারমিশন দিয়েছ কি?';
      await _finish(msg, leave: false);
    }
  }

  Future<_PeerConn> _newPeer(int userId) async {
    final old = peers.remove(userId);
    try {
      await old?.pc.close();
    } catch (_) {}
    final pc = await createPeerConnection({'iceServers': iceServers, 'sdpSemantics': 'unified-plan'});
    for (final t in local!.getAudioTracks()) {
      await pc.addTrack(t, local!);
    }
    final conn = _PeerConn(userId, pc);
    pc.onIceCandidate = (RTCIceCandidate c) {
      if (c.candidate == null || c.candidate!.isEmpty) return;
      _signal(userId, 'ice', {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex});
    };
    peers[userId] = conn;
    return conn;
  }

  Future<void> _signal(int to, String type, Map<String, dynamic> payload) async {
    try {
      await Api.post('/api/group-call/signal', {'to_user': to, 'event_type': type, 'payload': payload});
    } catch (_) {}
  }

  Future<void> _connectTo(int userId, {required bool offer}) async {
    if (!offer || peers.containsKey(userId)) return;
    final conn = await _newPeer(userId);
    final o = await conn.pc.createOffer({'offerToReceiveAudio': 1});
    await conn.pc.setLocalDescription(o);
    await _signal(userId, 'offer', {'sdp': o.sdp, 'type': o.type});
  }

  Future<void> _poll() async {
    if (polling || finished) return;
    polling = true;
    try {
      final r = await Api.get('/api/group-call/poll?after_id=$lastSignal');
      if (r['active'] != true || r['left'] == true) {
        await _finish('কল শেষ হয়েছে', leave: false);
        return;
      }
      final list = ((r['participants'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final ids = list.map((e) => asInt(e['user_id'])).toSet();
      // people who left: close their connections
      for (final id in peers.keys.toList()) {
        if (!ids.contains(id)) {
          final c = peers.remove(id);
          try {
            await c?.pc.close();
          } catch (_) {}
        }
      }
      for (final raw in (r['signals'] as List?) ?? []) {
        final s = Map<String, dynamic>.from(raw as Map);
        lastSignal = asInt(s['id']);
        await _handleSignal(s);
      }
      if (mounted) setState(() => people = list);
    } catch (_) {
    } finally {
      polling = false;
    }
  }

  Future<void> _handleSignal(Map<String, dynamic> s) async {
    final from = asInt(s['from_id']);
    final type = s['event_type'];
    final data = s['payload'] is Map ? Map<String, dynamic>.from(s['payload'] as Map) : <String, dynamic>{};
    if (type == 'offer') {
      final conn = await _newPeer(from);
      await conn.pc.setRemoteDescription(RTCSessionDescription(data['sdp']?.toString(), 'offer'));
      conn.remoteSet = true;
      final a = await conn.pc.createAnswer({'offerToReceiveAudio': 1});
      await conn.pc.setLocalDescription(a);
      await _signal(from, 'answer', {'sdp': a.sdp, 'type': a.type});
      await _flush(conn);
    } else if (type == 'answer') {
      final conn = peers[from];
      if (conn == null) return;
      try {
        await conn.pc.setRemoteDescription(RTCSessionDescription(data['sdp']?.toString(), 'answer'));
        conn.remoteSet = true;
        await _flush(conn);
      } catch (_) {}
    } else if (type == 'ice') {
      final conn = peers[from];
      if (conn == null) return;
      final c = RTCIceCandidate(data['candidate']?.toString(), data['sdpMid']?.toString(), data['sdpMLineIndex'] is int ? data['sdpMLineIndex'] as int : asInt(data['sdpMLineIndex']));
      if (conn.remoteSet) {
        try {
          await conn.pc.addCandidate(c);
        } catch (_) {}
      } else {
        conn.pending.add(c);
      }
    }
  }

  Future<void> _flush(_PeerConn c) async {
    for (final i in List<RTCIceCandidate>.from(c.pending)) {
      try {
        await c.pc.addCandidate(i);
      } catch (_) {}
    }
    c.pending.clear();
  }

  Future<void> _closeAll() async {
    for (final c in peers.values) {
      try {
        await c.pc.close();
      } catch (_) {}
    }
    peers.clear();
    try {
      local?.getTracks().forEach((t) => t.stop());
      await local?.dispose();
    } catch (_) {}
    local = null;
  }

  Future<void> _finish(String message, {bool leave = true}) async {
    if (finished) return;
    finished = true;
    pollTimer?.cancel();
    clockTimer?.cancel();
    if (ready) Sfx.callEnd();
    if (leave) {
      try {
        await Api.post('/api/group-call/leave');
      } catch (_) {}
    }
    await _closeAll();
    await Native.setCallActive(false);
    await Native.stopCallService();
    if (Native.inPip.value) await Native.exitPip();
    if (!mounted) return;
    setState(() => status = message);
    await Future.delayed(const Duration(milliseconds: 700));
    if (mounted) Navigator.of(context).maybePop();
  }

  void _toggleMute() {
    muted = !muted;
    for (final t in local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    setState(() {});
  }

  void _toggleSpeaker() {
    speaker = !speaker;
    try {
      Helper.setSpeakerphoneOn(speaker);
    } catch (_) {}
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return PopScope(
      canPop: finished,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Native.enterPip();
      },
      child: Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: Native.inPip,
          builder: (context, pip, _) {
            if (pip) {
              return Container(
                color: Colors.black,
                child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.groups_rounded, color: Colors.white, size: 34),
                  const SizedBox(height: 6),
                  Text('${people.length + 1} জন • ${durText(seconds)}', style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ])),
              );
            }
            return SafeArea(
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                  child: Row(children: [
                    IconBtn(icon: Icons.keyboard_arrow_down_rounded, onTap: () => Native.enterPip()),
                    const Spacer(),
                    Column(children: [
                      Text('FAIRY TAIL কমিউনিটি', style: TextStyle(color: p.text, fontWeight: FontWeight.w700, fontSize: 16)),
                      Text(ready ? '${people.length + 1} জন • ${durText(seconds)}' : status, style: TextStyle(color: p.muted, fontSize: 12.5)),
                    ]),
                    const Spacer(),
                    const SizedBox(width: 48),
                  ]),
                ),
                Expanded(
                  child: GridView.count(
                    crossAxisCount: 2,
                    padding: const EdgeInsets.all(18),
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: .95,
                    children: [
                      _tile(p, 'তুমি', '', muted),
                      for (final person in people) _tile(p, (person['name'] ?? '').toString(), (person['avatar_url'] ?? '').toString(), false),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
                  child: Glass(
                    radius: 34,
                    blur: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                      _gBtn(p, muted ? Icons.mic_off_rounded : Icons.mic_rounded, 'মিউট', muted, _toggleMute),
                      _gBtn(p, speaker ? Icons.volume_up_rounded : Icons.volume_down_rounded, 'স্পিকার', speaker, _toggleSpeaker),
                      _gBtn(p, Icons.call_end_rounded, 'ছাড়ো', false, () => _finish('কল ছেড়েছ'), color: p.danger),
                    ]),
                  ),
                ),
              ]),
            );
          },
        ),
      ),
    );
  }

  Widget _tile(Pal p, String name, String avatar, bool isMuted) {
    return Glass(
      radius: 24,
      padding: const EdgeInsets.all(12),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Avatar(url: avatar, name: name, radius: 36),
        const SizedBox(height: 10),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (isMuted) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(Icons.mic_off_rounded, size: 14, color: p.danger)),
          Flexible(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 14.5))),
        ]),
      ]),
    );
  }

  Widget _gBtn(Pal p, IconData icon, String label, bool active, VoidCallback onTap, {Color? color}) {
    return Pressable(
      onTap: onTap,
      minSize: 48,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: color != null ? 62 : 54,
          height: color != null ? 62 : 54,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color ?? (active ? p.text : alpha(p.text, .12)),
            border: Border.all(color: alpha(Colors.white, .28)),
          ),
          child: Icon(icon, color: color != null ? Colors.white : (active ? p.bgBottom : p.text), size: 26),
        ),
        const SizedBox(height: 6),
        Text(label, style: TextStyle(fontSize: 11.5, color: p.muted)),
      ]),
    );
  }
}
