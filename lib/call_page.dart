import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'api.dart';
import 'glass.dart';
import 'util.dart';
import 'sound_service.dart';

/// একসাথে একটাই কল স্ক্রিন খোলা থাকবে।
class ActiveCall {
  static bool busy = false;
}

// ------------------------------------------------------------------ incoming screen
class IncomingCallPage extends StatefulWidget {
  final String callId;
  final int peerId;
  final String peerName;
  final String avatarUrl;
  const IncomingCallPage({super.key, required this.callId, required this.peerId, required this.peerName, required this.avatarUrl});

  @override
  State<IncomingCallPage> createState() => _IncomingCallPageState();
}

class _IncomingCallPageState extends State<IncomingCallPage> {
  Timer? _vibe;
  Timer? _watch;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    HapticFeedback.heavyImpact();
    SoundService.startRing();
    _vibe = Timer.periodic(const Duration(milliseconds: 1300), (_) => HapticFeedback.vibrate());
    _watch = Timer.periodic(const Duration(milliseconds: 1500), (_) => _check());
  }

  @override
  void dispose() {
    SoundService.stopCallSounds();
    _vibe?.cancel();
    _watch?.cancel();
    super.dispose();
  }

  // caller hung up / timed out?
  Future<void> _check() async {
    if (_done) return;
    try {
      final r = await Api.get('/api/calls/${widget.callId}/events?after_id=999999999');
      if (r['call_status'] != 'ringing' && mounted && !_done) {
        _done = true;
        Navigator.of(context).pop();
      }
    } catch (_) {}
  }

  Future<void> _decline() async {
    _done = true;
    try {
      await Api.patch('/api/calls/${widget.callId}', {'status': 'rejected'});
    } catch (_) {}
    if (mounted) Navigator.of(context).pop();
  }

  void _accept() {
    _done = true;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CallPage(
        peerId: widget.peerId,
        peerName: widget.peerName,
        avatarUrl: widget.avatarUrl,
        incoming: true,
        callId: widget.callId,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Column(children: [
            const SizedBox(height: 60),
            const Text('FAIRY TAIL ভয়েস কল', style: TextStyle(color: AppColors.muted, letterSpacing: 1.5)),
            const Spacer(),
            _PulsingAvatar(url: widget.avatarUrl, name: widget.peerName),
            const SizedBox(height: 26),
            Text(widget.peerName, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            const Text('তোমাকে কল করছে...', style: TextStyle(color: AppColors.mint, fontSize: 15)),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(40, 0, 40, 60),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                _roundBtn(Icons.call_end_rounded, AppColors.danger, 'রিজেক্ট', _decline),
                _roundBtn(Icons.call_rounded, AppColors.mint, 'রিসিভ', _accept),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

Widget _roundBtn(IconData icon, Color color, String label, VoidCallback onTap, {double size = 72, Color? iconColor}) {
  return GestureDetector(
    onTap: onTap,
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [color, alpha(color, .7)]),
          border: Border.all(color: alpha(Colors.white, .5)),
          boxShadow: [BoxShadow(color: alpha(color, .5), blurRadius: 26)],
        ),
        child: Icon(icon, color: iconColor ?? Colors.white, size: size * .45),
      ),
      const SizedBox(height: 8),
      Text(label, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
    ]),
  );
}

class _PulsingAvatar extends StatefulWidget {
  final String url;
  final String name;
  const _PulsingAvatar({required this.url, required this.name});
  @override
  State<_PulsingAvatar> createState() => _PulsingAvatarState();
}

class _PulsingAvatarState extends State<_PulsingAvatar> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(seconds: 2))..repeat();
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 260,
      height: 260,
      child: AnimatedBuilder(
        animation: c,
        builder: (_, __) => Stack(alignment: Alignment.center, children: [
          for (int i = 0; i < 3; i++) _ring((c.value + i / 3) % 1),
          Avatar(url: widget.url, name: widget.name, radius: 62),
        ]),
      ),
    );
  }

  Widget _ring(double t) {
    final size = 130 + 130 * t;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: alpha(AppColors.mint, (1 - t) * .55), width: 2),
      ),
    );
  }
}

// ------------------------------------------------------------------ active call (WebRTC audio)
class CallPage extends StatefulWidget {
  final int peerId;
  final String peerName;
  final String avatarUrl;
  final bool incoming;
  final String? callId;
  const CallPage({super.key, required this.peerId, required this.peerName, required this.avatarUrl, required this.incoming, this.callId});

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  RTCPeerConnection? pc;
  MediaStream? local;
  String? callId;
  int lastEventId = 0;
  Timer? pollTimer;
  Timer? clockTimer;
  Timer? ringTimeout;
  bool remoteSet = false;
  bool polling = false;
  bool finished = false;
  bool muted = false;
  bool speaker = false;
  bool connected = false;
  int seconds = 0;
  String status = 'কানেক্ট হচ্ছে...';
  final List<RTCIceCandidate> pendingIce = [];

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    pollTimer?.cancel();
    clockTimer?.cancel();
    ringTimeout?.cancel();
    _cleanup();
    super.dispose();
  }

  void _setStatus(String s) {
    if (mounted) setState(() => status = s);
  }

  Future<void> _sendEvent(String type, Map<String, dynamic> payload) async {
    final id = callId;
    if (id == null) return;
    try {
      await Api.post('/api/calls/$id/events', {'event_type': type, 'payload': payload});
    } catch (_) {}
  }

  Future<void> _start() async {
    try {
      final cfg = await Api.get('/api/calls/config');
      final ice = ((cfg['ice_servers'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

      local = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
        'video': false,
      });
      pc = await createPeerConnection({'iceServers': ice, 'sdpSemantics': 'unified-plan'});
      for (final t in local!.getAudioTracks()) {
        await pc!.addTrack(t, local!);
      }
      pc!.onIceCandidate = (RTCIceCandidate c) {
        if (c.candidate == null || c.candidate!.isEmpty) return;
        _sendEvent('ice', {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex});
      };
      pc!.onIceConnectionState = (RTCIceConnectionState s) {
        if (s == RTCIceConnectionState.RTCIceConnectionStateConnected || s == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          _onConnected();
        } else if (s == RTCIceConnectionState.RTCIceConnectionStateFailed) {
          _finish('কানেকশন ফেইল হয়েছে', hangup: true);
        }
      };

      if (widget.incoming) {
        callId = widget.callId;
        _setStatus('কানেক্ট হচ্ছে...');
        await Api.patch('/api/calls/$callId', {'status': 'accepted'});
      } else {
        final res = await Api.post('/api/calls/${widget.peerId}');
        callId = res['call_id'].toString();
        await SoundService.startCalling();
        final offer = await pc!.createOffer({'offerToReceiveAudio': 1});
        await pc!.setLocalDescription(offer);
        await _sendEvent('offer', {'sdp': offer.sdp, 'type': offer.type});
        _setStatus(res['peer_online'] == true ? 'রিং হচ্ছে...' : 'কলিং...');
        ringTimeout = Timer(const Duration(seconds: 55), () {
          if (!connected) _finish('উত্তর দেয়নি', hangup: true);
        });
      }
      pollTimer = Timer.periodic(const Duration(milliseconds: 1000), (_) => _poll());
      _poll();
    } catch (e) {
      final msg = e is ApiException ? e.message : 'কল শুরু করা যায়নি। মাইক্রোফোন পারমিশন দিয়েছ কি?';
      _finish(msg, hangup: callId != null);
    }
  }

  Future<void> _poll() async {
    if (polling || finished || callId == null) return;
    polling = true;
    try {
      final r = await Api.get('/api/calls/$callId/events?after_id=$lastEventId');
      final events = (r['events'] as List?) ?? [];
      for (final raw in events) {
        final e = Map<String, dynamic>.from(raw as Map);
        lastEventId = asInt(e['id']);
        await _handleEvent(e);
      }
      final st = r['call_status']?.toString() ?? '';
      if (st == 'rejected') {
        _finish('কল রিজেক্ট করা হয়েছে');
      } else if (st == 'ended' || st == 'missed') {
        _finish(connected ? 'কল শেষ' : 'কল শেষ হয়েছে');
      } else if (st == 'accepted' && !connected && !widget.incoming) {
        _setStatus('কানেক্ট হচ্ছে...');
      }
    } catch (_) {
    } finally {
      polling = false;
    }
  }

  Future<void> _handleEvent(Map<String, dynamic> e) async {
    final type = e['event_type'];
    final p = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : <String, dynamic>{};
    final peer = pc;
    if (peer == null) return;
    if (type == 'offer' && widget.incoming) {
      await peer.setRemoteDescription(RTCSessionDescription(p['sdp']?.toString(), p['type']?.toString() ?? 'offer'));
      remoteSet = true;
      final answer = await peer.createAnswer({'offerToReceiveAudio': 1});
      await peer.setLocalDescription(answer);
      await _sendEvent('answer', {'sdp': answer.sdp, 'type': answer.type});
      await _flushIce();
    } else if (type == 'answer' && !widget.incoming) {
      await peer.setRemoteDescription(RTCSessionDescription(p['sdp']?.toString(), p['type']?.toString() ?? 'answer'));
      remoteSet = true;
      await _flushIce();
    } else if (type == 'ice') {
      final c = RTCIceCandidate(p['candidate']?.toString(), p['sdpMid']?.toString(), p['sdpMLineIndex'] is int ? p['sdpMLineIndex'] as int : asInt(p['sdpMLineIndex']));
      if (remoteSet) {
        try {
          await peer.addCandidate(c);
        } catch (_) {}
      } else {
        pendingIce.add(c);
      }
    }
  }

  Future<void> _flushIce() async {
    final peer = pc;
    if (peer == null) return;
    for (final c in List<RTCIceCandidate>.from(pendingIce)) {
      try {
        await peer.addCandidate(c);
      } catch (_) {}
    }
    pendingIce.clear();
  }

  void _onConnected() {
    if (connected || finished) return;
    connected = true;
    SoundService.stopCallSounds();
    ringTimeout?.cancel();
    HapticFeedback.lightImpact();
    try {
      Helper.setSpeakerphoneOn(speaker);
    } catch (_) {}
    clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => seconds++);
    });
    _setStatus('কানেক্টেড');
  }

  Future<void> _cleanup() async {
    try {
      local?.getTracks().forEach((t) => t.stop());
      await local?.dispose();
    } catch (_) {}
    try {
      await pc?.close();
    } catch (_) {}
    local = null;
    pc = null;
  }

  Future<void> _finish(String message, {bool hangup = false}) async {
    if (finished) return;
    finished = true;
    SoundService.stopCallSounds();
    pollTimer?.cancel();
    clockTimer?.cancel();
    ringTimeout?.cancel();
    if (hangup && callId != null) {
      try {
        await Api.patch('/api/calls/$callId', {'status': 'ended'});
      } catch (_) {}
    }
    await _cleanup();
    if (!mounted) return;
    setState(() => status = message);
    await Future.delayed(const Duration(milliseconds: 900));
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
    return PopScope(
      canPop: finished,
      child: Scaffold(
        body: SafeArea(
          child: Column(children: [
            const SizedBox(height: 50),
            const Text('FAIRY TAIL ভয়েস কল', style: TextStyle(color: AppColors.muted, letterSpacing: 1.5)),
            const Spacer(),
            connected
                ? Avatar(url: widget.avatarUrl, name: widget.peerName, radius: 70)
                : _PulsingAvatar(url: widget.avatarUrl, name: widget.peerName),
            const SizedBox(height: 24),
            Text(widget.peerName, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            Text(connected ? durText(seconds) : status,
                style: TextStyle(color: connected ? AppColors.mint : AppColors.muted, fontSize: connected ? 20 : 15, fontWeight: FontWeight.w600)),
            const Spacer(),
            Glass(
              radius: 36,
              blur: 28,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                _roundBtn(muted ? Icons.mic_off_rounded : Icons.mic_rounded, muted ? AppColors.violet : const Color(0xFF3A4A86), 'মিউট', _toggleMute, size: 60),
                _roundBtn(speaker ? Icons.volume_up_rounded : Icons.volume_down_rounded, speaker ? AppColors.blue : const Color(0xFF3A4A86), 'স্পিকার', _toggleSpeaker, size: 60),
                _roundBtn(Icons.videocam_off_rounded, const Color(0xFF2A3560), 'ভিডিও', () => toast(context, 'ভিডিও কল শীঘ্রই আসছে 🎥'), size: 60),
                _roundBtn(Icons.call_end_rounded, AppColors.danger, 'শেষ', () => _finish('কল শেষ', hangup: true), size: 60),
              ]),
            ),
            const SizedBox(height: 36),
          ]),
        ),
      ),
    );
  }
}
