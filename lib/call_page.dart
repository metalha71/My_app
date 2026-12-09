import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'api.dart';
import 'glass.dart';
import 'native.dart';
import 'sounds.dart';
import 'util.dart';

/// Only one call screen at a time.
class ActiveCall {
  static bool busy = false;
}

Future<void> openCall(BuildContext context, {required int peerId, required String peerName, String avatarUrl = '', String kind = 'audio'}) async {
  if (ActiveCall.busy) return;
  ActiveCall.busy = true;
  try {
    await Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: null,
      pageBuilder: (_, __, ___) => CallPage(peerId: peerId, peerName: peerName, avatarUrl: avatarUrl, incoming: false, kind: kind),
    ));
  } finally {
    ActiveCall.busy = false;
  }
}

// ------------------------------------------------------------------ incoming call screen
class IncomingCallPage extends StatefulWidget {
  final String callId;
  final int peerId;
  final String peerName;
  final String avatarUrl;
  final String kind;
  const IncomingCallPage({super.key, required this.callId, required this.peerId, required this.peerName, required this.avatarUrl, this.kind = 'audio'});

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
    _startIncomingAlert();
    _watch = Timer.periodic(const Duration(milliseconds: 1500), (_) => _check());
  }

  Future<void> _startIncomingAlert() async {
    // Android ringer mode: 0=silent, 1=vibrate, 2=normal.
    final mode = await Native.getRingerMode();
    if (!mounted || _done) return;
    if (mode == 2) {
      Sfx.playRingtone();
    }
    if (mode == 1 || mode == 2) {
      HapticFeedback.heavyImpact();
      _vibe = Timer.periodic(const Duration(milliseconds: 1400), (_) => HapticFeedback.vibrate());
    }
  }

  @override
  void dispose() {
    _vibe?.cancel();
    _watch?.cancel();
    Sfx.stopRing();
    super.dispose();
  }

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
    Sfx.stopRing();
    try {
      await Api.patch('/api/calls/${widget.callId}', {'status': 'rejected'});
    } catch (_) {}
    if (mounted) Navigator.of(context).pop();
  }

  void _accept() {
    _done = true;
    Sfx.stopRing();
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: null,
      pageBuilder: (_, __, ___) => CallPage(peerId: widget.peerId, peerName: widget.peerName, avatarUrl: widget.avatarUrl, incoming: true, callId: widget.callId, kind: widget.kind),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final video = widget.kind == 'video';
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Column(children: [
            const SizedBox(height: 56),
            Text(video ? 'ভিডিও কল' : 'ভয়েস কল', style: TextStyle(color: p.muted, letterSpacing: 1.4, fontSize: 13)),
            const Spacer(),
            _PulsingAvatar(url: widget.avatarUrl, name: widget.peerName),
            const SizedBox(height: 22),
            Text(widget.peerName, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: p.text)),
            const SizedBox(height: 8),
            Text('তোমাকে কল করছে...', style: TextStyle(color: p.muted, fontSize: 15)),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(46, 0, 46, 56),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                _CallBtn(icon: Icons.call_end_rounded, label: 'রিজেক্ট', color: p.danger, size: 70, onTap: _decline),
                _CallBtn(icon: video ? Icons.videocam_rounded : Icons.call_rounded, label: 'রিসিভ', color: p.success, size: 70, onTap: _accept),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _CallBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final bool active;
  final double size;
  final VoidCallback onTap;
  const _CallBtn({required this.icon, required this.label, required this.onTap, this.color, this.active = false, this.size = 56});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final solid = color != null;
    return Pressable(
      onTap: onTap,
      minSize: 48,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: solid ? color : (active ? p.text : alpha(p.text, .12)),
            border: Border.all(color: alpha(Colors.white, .28)),
            boxShadow: solid ? [BoxShadow(color: alpha(color!, .45), blurRadius: 20)] : null,
          ),
          child: Icon(icon, size: size * .44, color: solid ? Colors.white : (active ? p.bgBottom : p.text)),
        ),
        const SizedBox(height: 6),
        Text(label, style: TextStyle(fontSize: 11.5, color: p.muted)),
      ]),
    );
  }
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
    final p = Pal.of(context);
    return SizedBox(
      width: 260,
      height: 260,
      child: AnimatedBuilder(
        animation: c,
        builder: (_, __) => Stack(alignment: Alignment.center, children: [
          for (int i = 0; i < 3; i++) _ring(p, (c.value + i / 3) % 1),
          Avatar(url: widget.url, name: widget.name, radius: 62),
        ]),
      ),
    );
  }

  Widget _ring(Pal p, double t) {
    final size = 130 + 130 * t;
    return Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: alpha(p.accent, (1 - t) * .5), width: 2)));
  }
}

// ------------------------------------------------------------------ active call (audio / video / screen share)
class CallPage extends StatefulWidget {
  final int peerId;
  final String peerName;
  final String avatarUrl;
  final bool incoming;
  final String? callId;
  final String kind;
  const CallPage({super.key, required this.peerId, required this.peerName, required this.avatarUrl, required this.incoming, this.callId, this.kind = 'audio'});

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  RTCPeerConnection? pc;
  MediaStream? local;
  MediaStream? vStream;
  RTCRtpSender? vSender;
  final RTCVideoRenderer localR = RTCVideoRenderer();
  final RTCVideoRenderer remoteR = RTCVideoRenderer();
  String? callId;
  int lastEventId = 0;
  Timer? pollTimer;
  Timer? clockTimer;
  Timer? ringTimeout;
  Timer? reconnectTimer;
  Timer? reconnectAttemptTimer;
  Timer? controlsTimer;
  bool controlsVisible = true;
  bool minimized = false;
  int networkLevel = 0;
  bool remoteSet = false;
  bool polling = false;
  bool finished = false;
  bool muted = false;
  bool speaker = false;
  bool connected = false;
  bool ringbackStarted = false;
  bool camOn = false;
  bool screenOn = false;
  bool frontCam = true;
  bool remoteVideo = false;
  bool remoteScreen = false;
  int seconds = 0;
  String status = 'কানেক্ট হচ্ছে...';
  final List<RTCIceCandidate> pendingIce = [];

  @override
  void initState() {
    super.initState();
    _boot();
    _showControls();
  }

  Future<void> _boot() async {
    try {
      await localR.initialize();
      await remoteR.initialize();
    } catch (_) {}
    await _start();
  }

  @override
  void dispose() {
    pollTimer?.cancel();
    clockTimer?.cancel();
    ringTimeout?.cancel();
    reconnectTimer?.cancel();
    reconnectAttemptTimer?.cancel();
    controlsTimer?.cancel();
    Sfx.stopRing();
    _cleanup();
    try {
      localR.dispose();
      remoteR.dispose();
    } catch (_) {}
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

  void _sendState() {
    _sendEvent('state', {'video': camOn || screenOn, 'screen': screenOn});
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
          if (mounted) setState(() => networkLevel = 4);
          _onConnected();
        } else if (s == RTCIceConnectionState.RTCIceConnectionStateChecking) {
          if (mounted) setState(() => networkLevel = 2);
          if (connected) _beginReconnect();
        } else if (s == RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
            s == RTCIceConnectionState.RTCIceConnectionStateFailed) {
          if (mounted) setState(() => networkLevel = s == RTCIceConnectionState.RTCIceConnectionStateFailed ? 0 : 1);
          _beginReconnect();
        } else if (s == RTCIceConnectionState.RTCIceConnectionStateNew) {
          if (mounted) setState(() => networkLevel = 1);
        }
      };
      pc!.onTrack = (RTCTrackEvent e) {
        if (e.track.kind == 'video' && e.streams.isNotEmpty) {
          remoteR.srcObject = e.streams.first;
          if (mounted) setState(() => remoteVideo = true);
        }
      };

      // keep the microphone alive when the app is minimised, and allow auto Picture-in-Picture
      await Native.startCallService(widget.peerName, widget.kind == 'video' ? 'ভিডিও কল চলছে' : 'ভয়েস কল চলছে');
      await Native.setCallActive(true);
      speaker = widget.kind == 'video';
      await Native.setCallAudioRoute(speaker);

      if (widget.kind == 'video') await _openCamera(negotiate: false);

      if (widget.incoming) {
        callId = widget.callId;
        _setStatus('কানেক্ট হচ্ছে...');
        await Api.patch('/api/calls/$callId', {'status': 'accepted'});
      } else {
        final res = await Api.post('/api/calls/${widget.peerId}?kind=${widget.kind}');
        callId = res['call_id'].toString();
        final offer = await pc!.createOffer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1});
        await pc!.setLocalDescription(offer);
        await _sendEvent('offer', {'sdp': offer.sdp, 'type': offer.type});
        final online = res['callee_online'] == true;
        _setStatus(online ? 'রিং হচ্ছে...' : 'কলিং...');
        Native.updateCallNotification(widget.peerName, online ? 'রিং হচ্ছে...' : 'কলিং...');
        if (online) {
          ringbackStarted = true;
          Sfx.playRingback();
        }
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
      if (!widget.incoming && !connected && st == 'ringing') {
        final online = r['peer_online'] == true;
        final nextStatus = online ? 'রিং হচ্ছে...' : 'কলিং...';
        if (status != nextStatus) {
          _setStatus(nextStatus);
          Native.updateCallNotification(widget.peerName, nextStatus);
        }
        if (online && !ringbackStarted) {
          ringbackStarted = true;
          Sfx.playRingback();
        } else if (!online && ringbackStarted) {
          ringbackStarted = false;
          Sfx.stopRing();
        }
      }
      if (st == 'rejected') {
        _finish('কল রিজেক্ট করা হয়েছে');
      } else if (st == 'ended' || st == 'missed') {
        _finish(connected ? 'কল শেষ' : 'কল শেষ হয়েছে');
      } else if (st == 'accepted' && !connected && !widget.incoming) {
        _setStatus('কানেক্ট হচ্ছে...');
        Native.updateCallNotification(widget.peerName, 'কানেক্ট হচ্ছে...');
      }
    } catch (_) {
    } finally {
      polling = false;
    }
  }

  Future<void> _handleEvent(Map<String, dynamic> e) async {
    final type = e['event_type'];
    final data = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : <String, dynamic>{};
    final peer = pc;
    if (peer == null) return;
    if (type == 'offer') {
      await peer.setRemoteDescription(RTCSessionDescription(data['sdp']?.toString(), 'offer'));
      remoteSet = true;
      final answer = await peer.createAnswer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1});
      await peer.setLocalDescription(answer);
      await _sendEvent('answer', {'sdp': answer.sdp, 'type': answer.type});
      await _flushIce();
    } else if (type == 'answer') {
      try {
        await peer.setRemoteDescription(RTCSessionDescription(data['sdp']?.toString(), 'answer'));
        remoteSet = true;
        await _flushIce();
      } catch (_) {}
    } else if (type == 'ice') {
      final c = RTCIceCandidate(data['candidate']?.toString(), data['sdpMid']?.toString(), data['sdpMLineIndex'] is int ? data['sdpMLineIndex'] as int : asInt(data['sdpMLineIndex']));
      if (remoteSet) {
        try {
          await peer.addCandidate(c);
        } catch (_) {}
      } else {
        pendingIce.add(c);
      }
    } else if (type == 'state') {
      if (mounted) {
        setState(() {
          remoteVideo = data['video'] == true;
          remoteScreen = data['screen'] == true;
        });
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

  Future<void> _renegotiate() async {
    final peer = pc;
    if (peer == null || finished) return;
    for (int i = 0; i < 20 && peer.signalingState != RTCSignalingState.RTCSignalingStateStable; i++) {
      await Future.delayed(const Duration(milliseconds: 150));
    }
    try {
      final offer = await peer.createOffer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1});
      await peer.setLocalDescription(offer);
      await _sendEvent('offer', {'sdp': offer.sdp, 'type': offer.type});
    } catch (_) {}
  }

  Future<void> _onConnected() async {
    if (finished) return;
    reconnectTimer?.cancel();
    reconnectAttemptTimer?.cancel();
    final wasConnected = connected;
    connected = true;
    ringTimeout?.cancel();
    if (mounted) setState(() => networkLevel = 4);
    _setStatus('কানেক্টেড');
    Native.updateCallNotification(widget.peerName, 'কলে আছো · ${durText(seconds)}');
    if (wasConnected) return;
    _showControls();
    Sfx.stopRing();
    ringbackStarted = false;
    Sfx.callConnect();
    await Native.setCallAudioRoute(speaker);
    clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => seconds++);
        Native.updateCallNotification(widget.peerName, 'কলে আছো · ${durText(seconds)}');
      }
    });
    _sendState();
  }

  void _beginReconnect() {
    if (finished) return;
    _setStatus('রিকানেক্ট হচ্ছে...');
    Native.updateCallNotification(widget.peerName, 'রিকানেক্ট হচ্ছে...');
    reconnectTimer ??= Timer(const Duration(seconds: 60), () {
      if (!finished && networkLevel < 4) _finish('নেটওয়ার্ক পাওয়া যায়নি', hangup: true);
    });
    reconnectAttemptTimer ??= Timer.periodic(const Duration(seconds: 5), (_) async {
      if (finished || networkLevel >= 4) return;
      final peer = pc;
      if (peer == null) return;
      try {
        final offer = await peer.createOffer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1, 'iceRestart': true});
        await peer.setLocalDescription(offer);
        await _sendEvent('offer', {'sdp': offer.sdp, 'type': offer.type});
      } catch (e) {
        debugPrint('ICE reconnect attempt failed: $e');
      }
    });
  }

  void _showControls() {
    controlsTimer?.cancel();
    if (mounted && !controlsVisible) setState(() => controlsVisible = true);
    controlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && connected && !minimized) setState(() => controlsVisible = false);
    });
  }

  void _restoreCall() {
    if (!mounted) return;
    setState(() => minimized = false);
    _showControls();
  }

  // ---- camera / screen share
  Future<void> _openCamera({bool negotiate = true}) async {
    try {
      final s = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {
          'facingMode': frontCam ? 'user' : 'environment',
          'width': {'ideal': 960},
          'height': {'ideal': 540},
          'frameRate': {'ideal': 24},
        },
      });
      await _attachVideo(s, screen: false, negotiate: negotiate);
    } catch (e) {
      debugPrint('Camera start failed: $e');
      if (mounted) toast(context, 'ক্যামেরা চালু হয়নি। Settings থেকে Camera permission Allow করো।');
    }
  }

  Future<void> _openScreen() async {
    try {
      // Android 14+ requires explicit MediaProjection consent before its
      // foreground service is promoted to the mediaProjection type.
      if (WebRTC.platformIsAndroid) {
        final granted = await Helper.requestCapturePermission();
        if (!granted) {
          if (mounted) toast(context, 'স্ক্রিন শেয়ারের অনুমতি দেওয়া হয়নি।');
          return;
        }
        await Native.startCallService(
          widget.peerName,
          'স্ক্রিন শেয়ার চলছে',
          mediaProjection: true,
        );
      }
      final s = await navigator.mediaDevices.getDisplayMedia({
        'video': {'frameRate': {'ideal': 15}},
        'audio': false,
      });
      await _attachVideo(s, screen: true);
    } catch (e) {
      debugPrint('Screen share failed: $e');
      if (mounted) toast(context, 'স্ক্রিন শেয়ার চালু হয়নি: ${e.toString()}');
    }
  }

  Future<void> _attachVideo(MediaStream s, {required bool screen, bool negotiate = true}) async {
    await _stopVideo(negotiate: false, notify: false);
    final tracks = s.getVideoTracks();
    if (tracks.isEmpty || pc == null) return;
    final track = tracks.first;
    vStream = s;
    if (screen) {
      track.onEnded = () {
        if (mounted && screenOn) _stopVideo();
      };
    }
    vSender = await pc!.addTrack(track, s);
    localR.srcObject = s;
    camOn = !screen;
    screenOn = screen;
    if (mounted) setState(() {});
    if (negotiate) await _renegotiate();
    _sendState();
  }

  Future<void> _stopVideo({bool negotiate = true, bool notify = true}) async {
    final wasScreenSharing = screenOn;
    final sender = vSender;
    vSender = null;
    if (sender != null) {
      try {
        await pc?.removeTrack(sender);
      } catch (_) {}
    }
    try {
      vStream?.getTracks().forEach((t) => t.stop());
      await vStream?.dispose();
    } catch (_) {}
    vStream = null;
    localR.srcObject = null;
    camOn = false;
    screenOn = false;
    if (wasScreenSharing) {
      await Native.startCallService(widget.peerName, 'কল চলছে', mediaProjection: false);
    }
    if (mounted) setState(() {});
    if (negotiate && sender != null) await _renegotiate();
    if (notify) _sendState();
  }

  Future<void> _toggleCamera() async {
    if (camOn) {
      await _stopVideo();
    } else {
      await _openCamera();
    }
  }

  Future<void> _toggleScreen() async {
    if (screenOn) {
      await _stopVideo();
    } else {
      await _openScreen();
    }
  }

  Future<void> _flipCamera() async {
    final tracks = vStream?.getVideoTracks() ?? <MediaStreamTrack>[];
    if (tracks.isEmpty || !camOn) return;
    try {
      await Helper.switchCamera(tracks.first);
      if (mounted) setState(() => frontCam = !frontCam);
    } catch (_) {}
  }

  void _toggleMute() {
    muted = !muted;
    for (final t in local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    setState(() {});
  }

  Future<void> _toggleSpeaker() async {
    final next = !speaker;
    final ok = await Native.setCallAudioRoute(next);
    if (!mounted) return;
    if (ok) {
      setState(() => speaker = next);
    } else {
      toast(context, 'স্পিকার পরিবর্তন করা যায়নি। আবার চেষ্টা করো।');
    }
  }

  Future<void> _minimize() async {
    if (!mounted) return;
    setState(() => minimized = true);
    controlsTimer?.cancel();
  }

  Future<void> _cleanup() async {
    try {
      await _stopVideo(negotiate: false, notify: false);
    } catch (_) {}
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
    pollTimer?.cancel();
    clockTimer?.cancel();
    ringTimeout?.cancel();
    reconnectTimer?.cancel();
    reconnectAttemptTimer?.cancel();
    controlsTimer?.cancel();
    Sfx.stopRing();
    if (connected) Sfx.callEnd();
    if (hangup && callId != null) {
      try {
        await Api.patch('/api/calls/$callId', {'status': 'ended'});
      } catch (_) {}
    }
    await _cleanup();
    await Native.setCallActive(false);
    await Native.resetCallAudioRoute();
    await Native.stopCallService();
    if (Native.inPip.value) await Native.exitPip();
    if (!mounted) return;
    setState(() => status = message);
    await Future.delayed(const Duration(milliseconds: 800));
    if (mounted) Navigator.of(context).maybePop();
  }

  // ------------------------------------------------------------ UI
  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return PopScope(
      canPop: finished,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _minimize();
      },
      child: ValueListenableBuilder<bool>(
        valueListenable: Native.inPip,
        builder: (context, pip, _) {
          if (pip) return Scaffold(body: _pipView(p));
          if (minimized) return _miniBubble(p);
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Listener(onPointerDown: (_) => _showControls(), child: _fullView(p)),
          );
        },
      ),
    );
  }

  Widget _miniBubble(Pal p) {
    return Stack(children: [
      Positioned(
        top: MediaQuery.of(context).padding.top + 10,
        right: 12,
        child: GestureDetector(
          onTap: _restoreCall,
          child: Glass(
            radius: 28,
            blur: 28,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Avatar(url: widget.avatarUrl, name: widget.peerName, radius: 18),
              const SizedBox(width: 9),
              Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.peerName, style: TextStyle(color: p.text, fontSize: 12, fontWeight: FontWeight.w700)),
                Text(connected ? durText(seconds) : status, style: TextStyle(color: p.success, fontSize: 11)),
              ]),
              const SizedBox(width: 8),
              Icon(Icons.open_in_full_rounded, size: 16, color: p.text),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _pipView(Pal p) {
    return Container(
      color: Colors.black,
      child: remoteVideo
          ? RTCVideoView(remoteR, objectFit: remoteScreen ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
          : Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Avatar(url: widget.avatarUrl, name: widget.peerName, radius: 26),
                const SizedBox(height: 8),
                Text(connected ? durText(seconds) : status, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
              ]),
            ),
    );
  }

  Widget _fullView(Pal p) {
    final showRemote = remoteVideo;
    return Stack(children: [
      Positioned.fill(
        child: showRemote
            ? ColoredBox(
                color: Colors.black,
                child: RTCVideoView(remoteR, objectFit: remoteScreen ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
              )
            : const SizedBox.shrink(),
      ),
      SafeArea(
        child: Column(children: [
          _topBar(p, showRemote),
          Expanded(
            child: Stack(children: [
              if (!showRemote)
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    connected ? Avatar(url: widget.avatarUrl, name: widget.peerName, radius: 70) : _PulsingAvatar(url: widget.avatarUrl, name: widget.peerName),
                    const SizedBox(height: 18),
                    Text(widget.peerName, style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800, color: p.text)),
                    const SizedBox(height: 8),
                    Text(connected ? durText(seconds) : status, style: TextStyle(color: connected ? p.success : p.muted, fontSize: connected ? 19 : 15, fontWeight: FontWeight.w600)),
                  ]),
                ),
              if (camOn)
                Positioned(
                  right: 14,
                  top: 6,
                  width: 104,
                  height: 144,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: DecoratedBox(
                      decoration: BoxDecoration(border: Border.all(color: alpha(Colors.white, .5)), borderRadius: BorderRadius.circular(18)),
                      child: RTCVideoView(localR, mirror: frontCam, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                    ),
                  ),
                ),
              if (screenOn)
                Positioned(
                  left: 20,
                  right: 20,
                  top: 6,
                  child: Glass(
                    radius: 16,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(children: [
                      Icon(Icons.screen_share_rounded, color: p.accent, size: 20),
                      const SizedBox(width: 10),
                      Expanded(child: Text('তোমার স্ক্রিন শেয়ার হচ্ছে', style: TextStyle(color: p.text, fontWeight: FontWeight.w600))),
                      Pressable(onTap: _toggleScreen, minSize: 40, child: Text('বন্ধ করো', style: TextStyle(color: p.danger, fontWeight: FontWeight.w700))),
                    ]),
                  ),
                ),
            ]),
          ),
          AnimatedSlide(
            offset: controlsVisible ? Offset.zero : const Offset(0, 1.15),
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeInOutCubic,
            child: AnimatedOpacity(
              opacity: controlsVisible ? 1 : 0,
              duration: const Duration(milliseconds: 260),
              child: IgnorePointer(ignoring: !controlsVisible, child: _controls(p)),
            ),
          ),
        ]),
      ),
    ]);
  }

  Widget _topBar(Pal p, bool overVideo) {
    final c = overVideo ? Colors.white : p.text;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      child: Row(children: [
        IconBtn(icon: Icons.keyboard_arrow_down_rounded, onTap: _minimize, tint: overVideo ? Colors.black : null),
        const Spacer(),
        if (overVideo)
          Glass(
            radius: 18,
            blur: 14,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            tint: Colors.black,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(widget.peerName, style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 14)),
              Text(connected ? durText(seconds) : status, style: TextStyle(color: alpha(c, .85), fontSize: 12)),
            ]),
          ),
        const Spacer(),
        if (connected) _NetworkBars(level: networkLevel, color: c),
        const SizedBox(width: 8),
        if (camOn) IconBtn(icon: Icons.cameraswitch_rounded, onTap: _flipCamera, tint: overVideo ? Colors.black : null) else const SizedBox(width: 48),
      ]),
    );
  }

  Widget _controls(Pal p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
      child: Glass(
        radius: 34,
        blur: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          _CallBtn(icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded, label: 'মিউট', active: muted, onTap: _toggleMute, size: 52),
          _CallBtn(icon: speaker ? Icons.volume_up_rounded : Icons.volume_down_rounded, label: 'স্পিকার', active: speaker, onTap: _toggleSpeaker, size: 52),
          _CallBtn(icon: camOn ? Icons.videocam_rounded : Icons.videocam_off_rounded, label: 'ক্যামেরা', active: camOn, onTap: _toggleCamera, size: 52),
          _CallBtn(icon: screenOn ? Icons.stop_screen_share_rounded : Icons.screen_share_rounded, label: 'স্ক্রিন', active: screenOn, onTap: _toggleScreen, size: 52),
          _CallBtn(icon: Icons.call_end_rounded, label: 'শেষ', color: p.danger, size: 58, onTap: () => _finish('কল শেষ', hangup: true)),
        ]),
      ),
    );
  }
}


class _NetworkBars extends StatelessWidget {
  final int level;
  final Color color;
  const _NetworkBars({required this.level, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(4, (i) => Container(
        width: 4,
        height: 6.0 + (i * 3.5),
        margin: const EdgeInsets.symmetric(horizontal: 1),
        decoration: BoxDecoration(
          color: i < level ? color : color.withOpacity(.22),
          borderRadius: BorderRadius.circular(3),
        ),
      )),
    );
  }
}
