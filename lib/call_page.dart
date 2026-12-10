import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'api.dart';
import 'glass.dart';
import 'native.dart';
import 'push.dart';
import 'sounds.dart';
import 'util.dart';

/// True while a call (or the incoming-call screen) is active, so no second call can start.
class ActiveCall {
  static bool busy = false;
}

double _num(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? 0;
}

// =====================================================================================
//  CallSession: the call itself. It lives outside any screen, so you can minimise the call,
//  chat inside the app, or even close the app window and the call keeps going.
// =====================================================================================
class CallSession extends ChangeNotifier {
  static final CallSession I = CallSession();

  bool active = false;
  int peerId = 0;
  String peerName = '';
  String avatarUrl = '';
  bool incoming = false;
  String kind = 'audio';
  String? callId;

  String status = '';
  bool connected = false;
  bool reconnecting = false;
  int seconds = 0;
  bool muted = false;
  bool speaker = false;
  bool camOn = false;
  bool screenOn = false;
  bool frontCam = true;
  bool remoteVideo = false;
  bool remoteScreen = false;
  int bars = 4;
  bool ending = false;
  bool fullscreenOpen = false;

  RTCPeerConnection? pc;
  MediaStream? local;
  MediaStream? vStream;
  RTCRtpSender? vSender;
  final RTCVideoRenderer localR = RTCVideoRenderer();
  final RTCVideoRenderer remoteR = RTCVideoRenderer();
  bool _renderersReady = false;

  int _lastEventId = 0;
  Timer? _pollTimer;
  Timer? _clockTimer;
  Timer? _ringTimeout;
  Timer? _statsTimer;
  Timer? _reconnectTimer;
  Timer? _restartTimer;
  bool _remoteSet = false;
  bool _polling = false;
  bool _iceBad = false;
  bool _pollBad = false;
  int _pollFailSince = 0;
  int _connectedAtMs = 0;
  bool _ringing = false;
  double _prevLost = 0;
  double _prevRecv = 0;
  final List<RTCIceCandidate> _pendingIce = [];

  void _ping() => notifyListeners();

  void _setStatus(String s) {
    status = s;
    _updateNotification();
    notifyListeners();
  }

  void _updateNotification() {
    final text = reconnecting ? 'রিকানেক্টিং...' : (connected ? (kind == 'video' ? 'ভিডিও কল চলছে' : 'ভয়েস কল চলছে') : status);
    Native.startCallService(peerName, text, connected ? _connectedAtMs : 0, screenOn);
  }

  Future<void> begin({required int peerId, required String name, String avatar = '', required String kind, bool incoming = false, String? callId}) async {
    if (active) return;
    active = true;
    ActiveCall.busy = true;
    this.peerId = peerId;
    peerName = name;
    avatarUrl = avatar;
    this.kind = kind;
    this.incoming = incoming;
    this.callId = callId;
    status = incoming ? 'কানেক্টিং...' : 'কলিং...';
    connected = false;
    reconnecting = false;
    seconds = 0;
    muted = false;
    speaker = kind == 'video';
    camOn = false;
    screenOn = false;
    frontCam = true;
    remoteVideo = false;
    remoteScreen = false;
    bars = 4;
    ending = false;
    _lastEventId = 0;
    _remoteSet = false;
    _iceBad = false;
    _pollBad = false;
    _pollFailSince = 0;
    _ringing = false;
    _pendingIce.clear();
    notifyListeners();
    Native.setCallActive(true);
    unawaited(_start());
  }

  Future<void> _sendEvent(String type, Map<String, dynamic> payload) async {
    final id = callId;
    if (id == null) return;
    try {
      await Api.post('/api/calls/$id/events', {'event_type': type, 'payload': payload});
    } catch (_) {}
  }

  void _sendState() => _sendEvent('state', {'video': camOn || screenOn, 'screen': screenOn});

  Future<void> _start() async {
    try {
      if (!_renderersReady) {
        await localR.initialize();
        await remoteR.initialize();
        _renderersReady = true;
      }
      final cfg = await Api.get('/api/calls/config');
      final ice = ((cfg['ice_servers'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

      // communication mode: lets the phone really switch between the ear speaker and the loudspeaker
      try {
        await Helper.setAndroidAudioConfiguration(AndroidAudioConfiguration.communication);
      } catch (_) {}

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
      pc!.onIceConnectionState = _onIceState;
      pc!.onTrack = (RTCTrackEvent e) {
        if (e.track.kind == 'video' && e.streams.isNotEmpty) {
          remoteR.srcObject = e.streams.first;
          remoteVideo = true;
          _ping();
        }
      };

      await Native.startCallService(peerName, status, 0);
      try {
        await Helper.setSpeakerphoneOn(speaker);
      } catch (_) {}

      if (kind == 'video') await openCamera(negotiate: false);

      if (incoming) {
        await Api.patch('/api/calls/$callId', {'status': 'accepted'});
      } else {
        final res = await Api.post('/api/calls/$peerId?kind=$kind');
        callId = res['call_id'].toString();
        _ringing = res['callee_online'] == true;
        _setStatus(_ringing ? 'রিং হচ্ছে...' : 'কলিং...');
        final offer = await pc!.createOffer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1});
        await pc!.setLocalDescription(offer);
        await _sendEvent('offer', {'sdp': offer.sdp, 'type': offer.type});
        Sfx.playRingback();
        _ringTimeout = Timer(const Duration(seconds: 55), () {
          if (!connected) end('উত্তর দেয়নি', hangup: true);
        });
      }
      _pollTimer = Timer.periodic(const Duration(milliseconds: 1000), (_) => _poll());
      _poll();
    } catch (e) {
      final msg = e is ApiException ? e.message : 'কল শুরু করা যায়নি। মাইক্রোফোন পারমিশন দিয়েছ কি?';
      await end(msg, hangup: callId != null);
    }
  }

  // ---- signalling
  Future<void> _poll() async {
    if (_polling || ending || callId == null) return;
    _polling = true;
    try {
      final r = await Api.get('/api/calls/$callId/events?after_id=$_lastEventId');
      _pollBad = false;
      _pollFailSince = 0;
      final events = (r['events'] as List?) ?? [];
      for (final raw in events) {
        final e = Map<String, dynamic>.from(raw as Map);
        _lastEventId = asInt(e['id']);
        await _handleEvent(e);
      }
      final st = r['call_status']?.toString() ?? '';
      if (st == 'rejected') {
        await end('কল রিজেক্ট করা হয়েছে');
        return;
      } else if (st == 'ended' || st == 'missed') {
        await end(connected ? 'কল শেষ' : 'কল শেষ হয়েছে');
        return;
      } else if (!incoming && !connected && st == 'ringing') {
        if (r['ringing'] == true && !_ringing) {
          _ringing = true;
          _setStatus('রিং হচ্ছে...');
        }
      } else if (st == 'accepted' && !connected && !incoming) {
        _setStatus('কানেক্টিং...');
      }
      _refreshReconnectState();
    } catch (_) {
      // our own internet is probably gone
      if (connected) {
        _pollFailSince = _pollFailSince == 0 ? DateTime.now().millisecondsSinceEpoch : _pollFailSince;
        if (DateTime.now().millisecondsSinceEpoch - _pollFailSince > 2500) {
          _pollBad = true;
          _refreshReconnectState();
        }
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _handleEvent(Map<String, dynamic> e) async {
    final type = e['event_type'];
    final data = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : <String, dynamic>{};
    final peer = pc;
    if (peer == null) return;
    if (type == 'offer') {
      await peer.setRemoteDescription(RTCSessionDescription(data['sdp']?.toString(), 'offer'));
      _remoteSet = true;
      final answer = await peer.createAnswer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1});
      await peer.setLocalDescription(answer);
      await _sendEvent('answer', {'sdp': answer.sdp, 'type': answer.type});
      await _flushIce();
    } else if (type == 'answer') {
      try {
        await peer.setRemoteDescription(RTCSessionDescription(data['sdp']?.toString(), 'answer'));
        _remoteSet = true;
        await _flushIce();
      } catch (_) {}
    } else if (type == 'ice') {
      final c = RTCIceCandidate(data['candidate']?.toString(), data['sdpMid']?.toString(), data['sdpMLineIndex'] is int ? data['sdpMLineIndex'] as int : asInt(data['sdpMLineIndex']));
      if (_remoteSet) {
        try {
          await peer.addCandidate(c);
        } catch (_) {}
      } else {
        _pendingIce.add(c);
      }
    } else if (type == 'state') {
      remoteVideo = data['video'] == true;
      remoteScreen = data['screen'] == true;
      _ping();
    }
  }

  Future<void> _flushIce() async {
    final peer = pc;
    if (peer == null) return;
    for (final c in List<RTCIceCandidate>.from(_pendingIce)) {
      try {
        await peer.addCandidate(c);
      } catch (_) {}
    }
    _pendingIce.clear();
  }

  Future<void> _renegotiate({bool restart = false}) async {
    final peer = pc;
    if (peer == null || ending) return;
    for (int i = 0; i < 20 && peer.signalingState != RTCSignalingState.RTCSignalingStateStable; i++) {
      await Future.delayed(const Duration(milliseconds: 150));
    }
    try {
      final offer = await peer.createOffer({'offerToReceiveAudio': 1, 'offerToReceiveVideo': 1, if (restart) 'iceRestart': true});
      await peer.setLocalDescription(offer);
      await _sendEvent('offer', {'sdp': offer.sdp, 'type': offer.type});
    } catch (_) {}
  }

  // ---- connection state, reconnect, network quality
  void _onIceState(RTCIceConnectionState s) {
    if (s == RTCIceConnectionState.RTCIceConnectionStateConnected || s == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
      _iceBad = false;
      if (!connected) {
        _onConnected();
      } else {
        _refreshReconnectState();
      }
    } else if (s == RTCIceConnectionState.RTCIceConnectionStateDisconnected || s == RTCIceConnectionState.RTCIceConnectionStateFailed) {
      if (connected) {
        _iceBad = true;
        _refreshReconnectState();
      } else if (s == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        end('কানেকশন ফেইল হয়েছে', hangup: true);
      }
    }
  }

  void _refreshReconnectState() {
    final bad = connected && (_iceBad || _pollBad);
    if (bad && !reconnecting) {
      reconnecting = true;
      bars = 1;
      _updateNotification();
      notifyListeners();
      // no network for a whole minute: the call ends by itself
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(const Duration(seconds: 60), () => end('নেটওয়ার্ক নেই, কল শেষ হয়েছে', hangup: true));
      // the caller keeps trying a fresh ICE negotiation
      _restartTimer?.cancel();
      if (!incoming) {
        _restartTimer = Timer.periodic(const Duration(seconds: 8), (_) {
          if (reconnecting && !_pollBad) _renegotiate(restart: true);
        });
      }
    } else if (!bad && reconnecting) {
      reconnecting = false;
      _reconnectTimer?.cancel();
      _restartTimer?.cancel();
      _updateNotification();
      notifyListeners();
    }
  }

  void _onConnected() {
    if (connected || ending) return;
    connected = true;
    _connectedAtMs = DateTime.now().millisecondsSinceEpoch;
    _ringTimeout?.cancel();
    Sfx.stopRing();
    Sfx.callConnect();
    try {
      Helper.setSpeakerphoneOn(speaker);
    } catch (_) {}
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      seconds++;
      notifyListeners();
    });
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) => _sampleStats());
    _setStatus('কানেক্টেড');
    _sendState();
  }

  Future<void> _sampleStats() async {
    final peer = pc;
    if (peer == null || ending) return;
    try {
      final reports = await peer.getStats();
      double rtt = -1;
      double lost = 0;
      double recv = 0;
      for (final r in reports) {
        final v = r.values;
        if (r.type == 'candidate-pair' && (v['nominated'] == true || v['state'] == 'succeeded')) {
          final x = _num(v['currentRoundTripTime']);
          if (x > 0) rtt = x;
        } else if (r.type == 'inbound-rtp' && (v['kind'] == 'audio' || v['mediaType'] == 'audio')) {
          lost = _num(v['packetsLost']);
          recv = _num(v['packetsReceived']);
        }
      }
      final dLost = math.max(0.0, lost - _prevLost);
      final dRecv = math.max(0.0, recv - _prevRecv);
      _prevLost = lost;
      _prevRecv = recv;
      final loss = (dLost + dRecv) > 0 ? dLost / (dLost + dRecv) : 0.0;
      var b = 4;
      if (rtt > .6) {
        b = math.min(b, 2);
      } else if (rtt > .3) {
        b = math.min(b, 3);
      }
      if (loss > .10) {
        b = math.min(b, 1);
      } else if (loss > .05) {
        b = math.min(b, 2);
      } else if (loss > .02) {
        b = math.min(b, 3);
      }
      if (reconnecting) b = 1;
      if (b != bars) {
        bars = b;
        notifyListeners();
      }
    } catch (_) {}
  }

  // ---- camera / screen share
  Future<void> openCamera({bool negotiate = true}) async {
    try {
      final s = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {'facingMode': frontCam ? 'user' : 'environment', 'width': {'ideal': 960}, 'height': {'ideal': 540}, 'frameRate': {'ideal': 24}},
      });
      await _attachVideo(s, screen: false, negotiate: negotiate);
    } catch (_) {
      lastError = 'ক্যামেরা চালু করা যায়নি। ক্যামেরা পারমিশন দিয়েছ কি?';
      notifyListeners();
    }
  }

  Future<void> openScreen() async {
    try {
      // Ask for screen-capture consent first, then activate Android's mediaProjection FGS type.
      final granted = await Helper.requestCapturePermission();
      if (granted != true) return;
      await Native.startCallService(peerName, connected ? 'স্ক্রিন শেয়ার চলছে' : status, connected ? _connectedAtMs : 0, true);
      final stream = await navigator.mediaDevices.getDisplayMedia({'video': {'frameRate': {'ideal': 15}}, 'audio': false});
      await _attachVideo(stream, screen: true);
    } catch (_) {
      await Native.startCallService(peerName, connected ? (kind == 'video' ? 'ভিডিও কল চলছে' : 'ভয়েস কল চলছে') : status, connected ? _connectedAtMs : 0, false);
      lastError = 'স্ক্রিন শেয়ার শুরু করা যায়নি।';
      notifyListeners();
    }
  }

  String? lastError;

  Future<void> _attachVideo(MediaStream s, {required bool screen, bool negotiate = true}) async {
    await stopVideo(negotiate: false, notify: false);
    final tracks = s.getVideoTracks();
    if (tracks.isEmpty || pc == null) return;
    final track = tracks.first;
    vStream = s;
    if (screen) {
      track.onEnded = () {
        if (screenOn) stopVideo();
      };
    }
    vSender = await pc!.addTrack(track, s);
    localR.srcObject = s;
    camOn = !screen;
    screenOn = screen;
    notifyListeners();
    if (negotiate) await _renegotiate();
    _sendState();
  }

  Future<void> stopVideo({bool negotiate = true, bool notify = true}) async {
    final wasScreen = screenOn;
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
    if (wasScreen && active && !ending) {
      await Native.startCallService(peerName, connected ? (kind == 'video' ? 'ভিডিও কল চলছে' : 'ভয়েস কল চলছে') : status, connected ? _connectedAtMs : 0, false);
    }
    notifyListeners();
    if (negotiate && sender != null) await _renegotiate();
    if (notify) _sendState();
  }

  Future<void> toggleCamera() async => camOn ? stopVideo() : openCamera();
  Future<void> toggleScreen() async => screenOn ? stopVideo() : openScreen();

  Future<void> flipCamera() async {
    final tracks = vStream?.getVideoTracks() ?? <MediaStreamTrack>[];
    if (tracks.isEmpty || !camOn) return;
    try {
      await Helper.switchCamera(tracks.first);
      frontCam = !frontCam;
      notifyListeners();
    } catch (_) {}
  }

  void toggleMute() {
    muted = !muted;
    for (final t in local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    notifyListeners();
  }

  Future<void> toggleSpeaker() async {
    speaker = !speaker;
    notifyListeners();
    try {
      await Helper.setSpeakerphoneOn(speaker);
    } catch (_) {}
  }

  // ---- end
  Future<void> end(String message, {bool hangup = false}) async {
    if (ending || !active) return;
    ending = true;
    status = message;
    _pollTimer?.cancel();
    _clockTimer?.cancel();
    _ringTimeout?.cancel();
    _statsTimer?.cancel();
    _reconnectTimer?.cancel();
    _restartTimer?.cancel();
    reconnecting = false;
    Sfx.stopRing();
    if (connected) Sfx.callEnd();
    notifyListeners();
    if (hangup && callId != null) {
      try {
        await Api.patch('/api/calls/$callId', {'status': 'ended'});
      } catch (_) {}
    }
    try {
      await stopVideo(negotiate: false, notify: false);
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
    await Native.setCallActive(false);
    await Native.stopCallService();
    if (Native.inPip.value) await Native.exitPip();
    await Future.delayed(const Duration(milliseconds: 900));
    active = false;
    ActiveCall.busy = false;
    connected = false;
    notifyListeners();
  }

  void setFullscreen(bool open) {
    fullscreenOpen = open;
    // Keep Android PiP eligible when the in-app call page is minimized.
    Native.setCallActive(active);
    notifyListeners();
  }
}

/// Starts a call and opens the call screen.
Future<void> openCall(BuildContext context, {required int peerId, required String peerName, String avatarUrl = '', String kind = 'audio'}) async {
  final s = CallSession.I;
  if (s.active || ActiveCall.busy) {
    openCallScreen();
    return;
  }
  await s.begin(peerId: peerId, name: peerName, avatar: avatarUrl, kind: kind);
  openCallScreen();
}

/// Opens (or returns to) the full call screen.
void openCallScreen() {
  final s = CallSession.I;
  if (!s.active || s.fullscreenOpen) return;
  final nav = appNavKey.currentState;
  if (nav == null) return;
  s.setFullscreen(true);
  nav.push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const CallPage())).whenComplete(() => s.setFullscreen(false));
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
    cancelCallNotification();
    _ring();
    _watch = Timer.periodic(const Duration(milliseconds: 1500), (_) => _check());
  }

  Future<void> _ring() async {
    // ringer switch: 0 silent, 1 vibrate only, 2 normal
    final mode = await Native.ringerMode();
    if (mode >= 2) Sfx.playRingtone();
    if (mode >= 1) {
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

  Future<void> _accept() async {
    _done = true;
    Sfx.stopRing();
    final nav = Navigator.of(context);
    nav.pop();
    await CallSession.I.begin(peerId: widget.peerId, name: widget.peerName, avatar: widget.avatarUrl, kind: widget.kind, incoming: true, callId: widget.callId);
    openCallScreen();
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
            PulsingAvatar(url: widget.avatarUrl, name: widget.peerName),
            const SizedBox(height: 22),
            Text(widget.peerName, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: p.text)),
            const SizedBox(height: 8),
            Text('তোমাকে কল করছে...', style: TextStyle(color: p.muted, fontSize: 15)),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(46, 0, 46, 56),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                CallBtn(icon: Icons.call_end_rounded, label: 'রিজেক্ট', color: p.danger, size: 70, onTap: _decline),
                CallBtn(icon: video ? Icons.videocam_rounded : Icons.call_rounded, label: 'রিসিভ', color: p.success, size: 70, onTap: _accept),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class CallBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final bool active;
  final double size;
  final VoidCallback onTap;
  const CallBtn({super.key, required this.icon, required this.label, required this.onTap, this.color, this.active = false, this.size = 56});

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

class PulsingAvatar extends StatefulWidget {
  final String url;
  final String name;
  const PulsingAvatar({super.key, required this.url, required this.name});
  @override
  State<PulsingAvatar> createState() => _PulsingAvatarState();
}

class _PulsingAvatarState extends State<PulsingAvatar> with SingleTickerProviderStateMixin {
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

/// Four rising bars, like phone signal.
class SignalBars extends StatelessWidget {
  final int bars;
  final Color color;
  const SignalBars({super.key, required this.bars, required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 24,
      height: 18,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        for (int i = 0; i < 4; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: 4,
            height: 5.0 + i * 4,
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(2), color: i < bars ? color : alpha(color, .28)),
          ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ full call screen
class CallPage extends StatefulWidget {
  const CallPage({super.key});
  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  final CallSession s = CallSession.I;
  bool controlsVisible = true;
  Timer? _hideTimer;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    s.addListener(_onSession);
    _armHide();
  }

  @override
  void dispose() {
    s.removeListener(_onSession);
    _hideTimer?.cancel();
    super.dispose();
  }

  void _onSession() {
    if (!mounted) return;
    if (!s.active && !_closing) {
      _closing = true;
      Navigator.of(context).maybePop();
      return;
    }
    if (s.lastError != null) {
      final msg = s.lastError!;
      s.lastError = null;
      toast(context, msg);
    }
    setState(() {});
  }

  // after 3 seconds without touch the glass control bar slides away
  void _armHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && s.connected) setState(() => controlsVisible = false);
    });
  }

  void _touched() {
    if (!controlsVisible) setState(() => controlsVisible = true);
    _armHide();
  }

  Future<void> _minimize() async {
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return PopScope(
      canPop: true,
      child: Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: Native.inPip,
          builder: (context, pip, _) => pip ? _pipView(p) : Listener(behavior: HitTestBehavior.translucent, onPointerDown: (_) => _touched(), child: _fullView(p)),
        ),
      ),
    );
  }

  Widget _pipView(Pal p) {
    return Container(
      color: Colors.black,
      child: s.remoteVideo
          ? RTCVideoView(s.remoteR, objectFit: s.remoteScreen ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
          : Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Avatar(url: s.avatarUrl, name: s.peerName, radius: 26),
                const SizedBox(height: 8),
                Text(s.connected ? durText(s.seconds) : s.status, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
              ]),
            ),
    );
  }

  String get _timerText => s.reconnecting ? 'রিকানেক্টিং...' : (s.connected ? durText(s.seconds) : s.status);

  Widget _fullView(Pal p) {
    final showRemote = s.remoteVideo;
    final hidden = !controlsVisible && s.connected;
    return Stack(children: [
      Positioned.fill(
        child: showRemote
            ? ColoredBox(color: Colors.black, child: RTCVideoView(s.remoteR, objectFit: s.remoteScreen ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover))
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
                    s.connected ? Avatar(url: s.avatarUrl, name: s.peerName, radius: 70) : PulsingAvatar(url: s.avatarUrl, name: s.peerName),
                    const SizedBox(height: 18),
                    Text(s.peerName, style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800, color: p.text)),
                    const SizedBox(height: 8),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: Text(_timerText, key: ValueKey(s.reconnecting ? 'r' : (s.connected ? 't' : s.status)), style: TextStyle(color: s.reconnecting ? p.danger : (s.connected ? p.success : p.muted), fontSize: s.connected && !s.reconnecting ? 19 : 15.5, fontWeight: FontWeight.w600)),
                    ),
                  ]),
                ),
              if (s.camOn)
                Positioned(
                  right: 14,
                  top: 6,
                  width: 104,
                  height: 144,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: DecoratedBox(
                      decoration: BoxDecoration(border: Border.all(color: alpha(Colors.white, .5)), borderRadius: BorderRadius.circular(18)),
                      child: RTCVideoView(s.localR, mirror: s.frontCam, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                    ),
                  ),
                ),
              if (s.screenOn)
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
                      Pressable(onTap: s.toggleScreen, minSize: 40, child: Text('বন্ধ করো', style: TextStyle(color: p.danger, fontWeight: FontWeight.w700))),
                    ]),
                  ),
                ),
            ]),
          ),
          AnimatedSlide(
            offset: hidden ? const Offset(0, 1.6) : Offset.zero,
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeInOutCubic,
            child: AnimatedOpacity(
              opacity: hidden ? 0 : 1,
              duration: const Duration(milliseconds: 320),
              child: IgnorePointer(ignoring: hidden, child: _controls(p)),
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
        // the timer stays up here
        if (overVideo || s.connected || s.reconnecting)
          Glass(
            radius: 18,
            blur: 14,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            tint: overVideo ? Colors.black : null,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(s.peerName, style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 14)),
              Text(_timerText, style: TextStyle(color: s.reconnecting ? p.danger : alpha(c, .85), fontSize: 12.5, fontWeight: FontWeight.w600)),
            ]),
          ),
        const Spacer(),
        if (s.camOn) IconBtn(icon: Icons.cameraswitch_rounded, onTap: s.flipCamera, tint: overVideo ? Colors.black : null),
        Padding(
          padding: const EdgeInsets.only(left: 6, right: 4),
          child: Glass(
            radius: 16,
            blur: 14,
            shadow: false,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            tint: overVideo ? Colors.black : null,
            child: SignalBars(bars: s.connected ? s.bars : 0, color: s.reconnecting || s.bars <= 1 ? p.danger : (overVideo ? Colors.white : p.text)),
          ),
        ),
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
          CallBtn(icon: s.muted ? Icons.mic_off_rounded : Icons.mic_rounded, label: 'মিউট', active: s.muted, onTap: s.toggleMute, size: 52),
          CallBtn(icon: s.speaker ? Icons.volume_up_rounded : Icons.phone_in_talk_rounded, label: s.speaker ? 'স্পিকার' : 'কান', active: s.speaker, onTap: s.toggleSpeaker, size: 52),
          CallBtn(icon: s.camOn ? Icons.videocam_rounded : Icons.videocam_off_rounded, label: 'ক্যামেরা', active: s.camOn, onTap: s.toggleCamera, size: 52),
          CallBtn(icon: s.screenOn ? Icons.stop_screen_share_rounded : Icons.screen_share_rounded, label: 'স্ক্রিন', active: s.screenOn, onTap: s.toggleScreen, size: 52),
          CallBtn(icon: Icons.call_end_rounded, label: 'শেষ', color: p.danger, size: 58, onTap: () => s.end('কল শেষ', hangup: true)),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ small floating call (inside the app)
class MiniCallOverlay extends StatefulWidget {
  const MiniCallOverlay({super.key});
  @override
  State<MiniCallOverlay> createState() => _MiniCallOverlayState();
}

class _MiniCallOverlayState extends State<MiniCallOverlay> {
  Offset? pos; // top-left offset; null = default corner

  @override
  Widget build(BuildContext context) {
    final s = CallSession.I;
    return AnimatedBuilder(
      animation: Listenable.merge([s, Native.inPip]),
      builder: (context, _) {
        if (!s.active || s.fullscreenOpen || Native.inPip.value) return const SizedBox.shrink();
        final p = Pal.of(context);
        final size = MediaQuery.of(context).size;
        final top = MediaQuery.of(context).padding.top;
        final video = s.remoteVideo;
        final w = video ? 110.0 : 218.0;
        final h = video ? 156.0 : 52.0;
        final def = Offset(size.width - w - 10, top + 8);
        final o = pos ?? def;
        final x = o.dx.clamp(6.0, size.width - w - 6);
        final y = o.dy.clamp(top + 4, size.height - h - 90);
        return Positioned(
          left: x,
          top: y,
          width: w,
          height: h,
          child: GestureDetector(
            onPanUpdate: (d) => setState(() => pos = Offset(x + d.delta.dx, y + d.delta.dy)),
            onTap: openCallScreen,
            child: video
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Stack(children: [
                      Positioned.fill(child: ColoredBox(color: Colors.black, child: RTCVideoView(s.remoteR, objectFit: s.remoteScreen ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover))),
                      Positioned(left: 0, right: 0, bottom: 0, child: Container(padding: const EdgeInsets.symmetric(vertical: 5), color: alpha(Colors.black, .5), child: Text(s.reconnecting ? 'রিকানেক্টিং...' : (s.connected ? durText(s.seconds) : s.status), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)))),
                    ]),
                  )
                : Glass(
                    radius: 26,
                    blur: 26,
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                    child: Row(children: [
                      Avatar(url: s.avatarUrl, name: s.peerName, radius: 17),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(s.peerName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: p.text)),
                          Text(s.reconnecting ? 'রিকানেক্টিং...' : (s.connected ? durText(s.seconds) : s.status), maxLines: 1, style: TextStyle(fontSize: 11.5, color: s.reconnecting ? p.danger : p.success, fontWeight: FontWeight.w600)),
                        ]),
                      ),
                      Pressable(onTap: s.toggleMute, minSize: 36, child: Icon(s.muted ? Icons.mic_off_rounded : Icons.mic_rounded, size: 19, color: s.muted ? p.danger : p.text)),
                      Pressable(
                        onTap: () => s.end('কল শেষ', hangup: true),
                        minSize: 36,
                        child: Container(width: 28, height: 28, decoration: BoxDecoration(shape: BoxShape.circle, color: p.danger), child: const Icon(Icons.call_end_rounded, size: 15, color: Colors.white)),
                      ),
                    ]),
                  ),
          ),
        );
      },
    );
  }
}
