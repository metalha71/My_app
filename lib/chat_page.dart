import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'api.dart';
import 'call_page.dart';
import 'chat_widgets.dart';
import 'emoji_data.dart';
import 'glass.dart';
import 'group_call.dart';
import 'local_store.dart';
import 'picker.dart';
import 'profile.dart';
import 'sounds.dart';
import 'util.dart';

enum _Panel { none, emoji, sticker }

class ChatPage extends StatefulWidget {
  final bool group;
  final int? peerId;
  final int? groupId;
  final String title;
  final String avatarUrl;
  const ChatPage({super.key, required this.group, this.peerId, this.groupId, required this.title, this.avatarUrl = ''});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final input = TextEditingController();
  final searchCtl = TextEditingController();
  final focus = FocusNode();
  final scroll = ScrollController();
  final AudioRecorder recorder = AudioRecorder();

  List<Map<String, dynamic>> messages = [];
  bool loading = true;
  bool sending = false;
  String _sig = '';
  Timer? _poll;
  int _maxId = -1;

  int peerReadId = 0;
  bool peerTyping = false;
  List<String> groupTyping = [];
  Map<String, dynamic> peer = {};
  int onlineCount = 0;
  bool blockedByMe = false;
  bool blockedMe = false;

  // community call
  Map<String, dynamic>? activeCall;
  bool canStartCall = false;
  Timer? _callPoll;

  Map<String, dynamic>? replyTo;
  Map<String, dynamic>? editing;
  _Panel panel = _Panel.none;
  int emojiCat = 0;
  int stickerPack = 0;
  bool searching = false;
  bool showDown = false;
  DateTime _lastTypingPing = DateTime.fromMillisecondsSinceEpoch(0);

  bool recording = false;
  bool uploadingMedia = false;
  int recSeconds = 0;
  Timer? _recTimer;
  StreamSubscription? _ampSub;
  final List<double> levels = [];

  bool get isCustomGroup => widget.groupId != null;
  String get roomKey => LocalStore.roomKey(group: widget.group, peerId: widget.peerId, groupId: widget.groupId);
  String get endpoint => isCustomGroup ? '/api/groups/${widget.groupId}/messages' : (widget.group ? '/api/chat/public' : '/api/chat/dm/${widget.peerId}');
  String get typingRoom => isCustomGroup ? 'group:${widget.groupId}' : (widget.group ? 'public' : 'dm:${widget.peerId}');

  @override
  void initState() {
    super.initState();
    _loadCached();
    refresh();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
    if (widget.group && !isCustomGroup) {
      _loadCall();
      _callPoll = Timer.periodic(const Duration(seconds: 5), (_) => _loadCall());
    }
    input.addListener(_onTextChanged);
    focus.addListener(() {
      if (focus.hasFocus && panel != _Panel.none) setState(() => panel = _Panel.none);
    });
    scroll.addListener(() {
      final far = scroll.hasClients && scroll.offset > 320;
      if (far != showDown) setState(() => showDown = far);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _callPoll?.cancel();
    _recTimer?.cancel();
    _ampSub?.cancel();
    input.dispose();
    searchCtl.dispose();
    focus.dispose();
    scroll.dispose();
    recorder.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    setState(() {});
    final now = DateTime.now();
    if (input.text.isNotEmpty && editing == null && now.difference(_lastTypingPing).inSeconds >= 3) {
      _lastTypingPing = now;
      Api.post('/api/chat/typing', {'room': typingRoom}).catchError((_) => <String, dynamic>{});
    }
  }

  /// Show what is already saved on the phone right away (works offline too).
  Future<void> _loadCached() async {
    final cached = await LocalStore.load(roomKey);
    if (!mounted || cached.isEmpty || !loading) return;
    setState(() {
      messages = cached;
      _maxId = asInt(cached.last['id']);
      loading = false;
    });
  }

  Future<void> _loadCall() async {
    try {
      final r = await Api.get('/api/group-call');
      if (!mounted) return;
      setState(() {
        activeCall = r['active'] is Map ? Map<String, dynamic>.from(r['active'] as Map) : null;
        canStartCall = r['can_start'] == true;
      });
    } catch (_) {}
  }

  Future<void> refresh() async {
    try {
      final r = await Api.get(endpoint);
      final serverList = ((r['messages'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final list = await LocalStore.merge(roomKey, serverList);
      final sig = jsonEncode([
        list.map((m) => [m['id'], m['deleted'], m['edited'], m['reactions']]).toList(),
        r['peer_read_id'],
        r['typing'],
        r['online_count'],
        r['blocked_by_me'],
        r['blocked_me'],
      ]);
      Map<String, dynamic> newPeer = peer;
      if (r['peer'] is Map) newPeer = Map<String, dynamic>.from(r['peer'] as Map);
      final typingList = widget.group ? ((r['typing'] as List?) ?? []).map((e) => e.toString()).toList() : <String>[];
      if (!mounted) return;
      final changed = sig != _sig || newPeer.toString() != peer.toString();
      _sig = sig;
      if (changed || loading) {
        // soft sound for a new incoming message while the chat is open
        final newest = list.isEmpty ? 0 : asInt(list.last['id']);
        if (_maxId >= 0 && newest > _maxId && list.isNotEmpty && asInt(list.last['sender_id']) != Session.userId && list.last['media_type'] != 'call') {
          Sfx.messageIn();
        }
        if (newest > _maxId) _maxId = newest;
        setState(() {
          messages = list;
          peerReadId = asInt(r['peer_read_id']);
          peerTyping = !widget.group && r['typing'] == true;
          groupTyping = typingList;
          peer = newPeer;
          onlineCount = asInt(r['online_count']);
          blockedByMe = r['blocked_by_me'] == true;
          blockedMe = r['blocked_me'] == true;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted && loading) {
        setState(() => loading = false);
        if (messages.isEmpty) toast(context, e.toString());
      }
    }
  }

  // ------------------------------------------------------------ sending
  Future<void> _sendPayload(Map<String, dynamic> payload, {bool scrollDown = true}) async {
    if (replyTo != null) payload['reply_to'] = asInt(replyTo!['id']);
    await Api.post(endpoint, payload);
    if (mounted) setState(() => replyTo = null);
    await refresh();
    if (scrollDown && scroll.hasClients) scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  Future<void> sendText() async {
    final text = input.text.trim();
    if (text.isEmpty || sending) return;
    if (editing != null) {
      final id = editing!['id'];
      input.clear();
      setState(() {
        editing = null;
        sending = true;
      });
      try {
        await Api.patch('/api/chat/message/$id', {'body': text});
        await refresh();
      } catch (e) {
        if (mounted) toast(context, e.toString());
      }
      if (mounted) setState(() => sending = false);
      return;
    }
    input.clear();
    setState(() => sending = true);
    try {
      await _sendPayload({'body': text, 'media_type': 'text'});
    } catch (e) {
      input.text = text;
      if (mounted) toast(context, e.toString());
    }
    if (mounted) setState(() => sending = false);
  }

  Future<void> sendSticker(String emoji) async {
    try {
      await _sendPayload({'body': emoji, 'media_type': 'sticker'});
      if (mounted) setState(() => panel = _Panel.none);
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  Future<void> pickImage(ImageSource source) async {
    try {
      final x = await ImagePicker().pickImage(source: source, maxWidth: 1600, imageQuality: 82);
      if (x == null) return;
      setState(() => uploadingMedia = true);
      final up = await Api.upload('/api/chat/image', x.path, filename: 'photo.jpg');
      await _sendPayload({'body': '', 'media_url': up['media_url'], 'media_type': 'image'});
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
    if (mounted) setState(() => uploadingMedia = false);
  }

  Future<void> pickFile() async {
    try {
      final res = await FilePicker.platform.pickFiles();
      if (res == null || res.files.isEmpty) return;
      final f = res.files.single;
      if (f.path == null) return;
      setState(() => uploadingMedia = true);
      final up = await Api.upload('/api/chat/file', f.path!, filename: f.name);
      await _sendPayload({'body': jsonEncode({'name': up['name'] ?? f.name, 'size': up['size'] ?? f.size}), 'media_url': up['media_url'], 'media_type': 'file'});
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
    if (mounted) setState(() => uploadingMedia = false);
  }

  void _attachSheet() {
    FocusScope.of(context).unfocus();
    final p = Pal.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SheetGlass(
        padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 10),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          _attachItem(p, Icons.photo_library_rounded, 'গ্যালারি', const Color(0xFF8E5CF5), () {
            Navigator.pop(ctx);
            pickImage(ImageSource.gallery);
          }),
          _attachItem(p, Icons.photo_camera_rounded, 'ক্যামেরা', const Color(0xFFE5486B), () {
            Navigator.pop(ctx);
            pickImage(ImageSource.camera);
          }),
          _attachItem(p, Icons.insert_drive_file_rounded, 'ফাইল', const Color(0xFF2F80ED), () {
            Navigator.pop(ctx);
            pickFile();
          }),
        ]),
      ),
    );
  }

  Widget _attachItem(Pal p, IconData icon, String label, Color color, VoidCallback onTap) => Pressable(
        onTap: onTap,
        minSize: 60,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [color, alpha(color, .7)])),
            child: Icon(icon, color: Colors.white, size: 26),
          ),
          const SizedBox(height: 8),
          Text(label, style: TextStyle(fontSize: 12.5, color: p.text)),
        ]),
      );

  // ------------------------------------------------------------ voice recording
  Future<void> startRecording() async {
    try {
      if (!await recorder.hasPermission()) {
        if (mounted) toast(context, 'ভয়েস মেসেজ পাঠাতে Microphone permission দিতে হবে।');
        return;
      }
      HapticFeedback.mediumImpact();
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/fairy_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100), path: path);
      recSeconds = 0;
      levels.clear();
      _ampSub?.cancel();
      _ampSub = recorder.onAmplitudeChanged(const Duration(milliseconds: 90)).listen((amp) {
        final lv = ((amp.current + 45) / 45).clamp(0.0, 1.0);
        levels.add(lv);
        if (levels.length > 60) levels.removeAt(0);
        if (mounted) setState(() {});
      });
      _recTimer?.cancel();
      _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => recSeconds++);
        if (recSeconds >= 300) finishRecording(send: true);
      });
      setState(() {
        recording = true;
        panel = _Panel.none;
      });
    } catch (e) {
      if (mounted) toast(context, 'রেকর্ডিং শুরু হয়নি।');
    }
  }

  Future<void> finishRecording({required bool send}) async {
    _recTimer?.cancel();
    _ampSub?.cancel();
    if (!recording) return;
    final seconds = recSeconds;
    setState(() {
      recording = false;
      recSeconds = 0;
    });
    try {
      final path = await recorder.stop();
      if (!send || path == null || seconds < 1) return;
      setState(() => uploadingMedia = true);
      final up = await Api.upload('/api/chat/voice', path, filename: 'voice-message.m4a');
      await _sendPayload({'body': '$seconds', 'media_url': up['media_url'], 'media_type': 'voice'});
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
    if (mounted) setState(() => uploadingMedia = false);
  }

  // ------------------------------------------------------------ message actions
  Future<void> _react(Map<String, dynamic> m, String emoji) async {
    try {
      await Api.post('/api/chat/message/${m['id']}/react', {'emoji': emoji});
      await refresh();
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  Future<void> _forward(Map<String, dynamic> m) async {
    final target = await pickContact(context, title: 'ফরওয়ার্ড করো', includeCommunity: true);
    if (target == null) return;
    final type = (m['media_type'] ?? 'text').toString();
    final payload = <String, dynamic>{'body': (m['body'] ?? '').toString(), 'media_url': (m['media_url'] ?? '').toString(), 'media_type': type};
    try {
      if (target['community'] == true) {
        await Api.post('/api/chat/public', payload);
      } else {
        await Api.post('/api/chat/dm/${asInt(target['id'])}', payload);
      }
      if (mounted) toast(context, 'ফরওয়ার্ড করা হয়েছে।');
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  void _messageMenu(Map<String, dynamic> m) {
    final p = Pal.of(context);
    final deleted = m['deleted'] == true;
    final mine = asInt(m['sender_id']) == Session.userId;
    final type = (m['media_type'] ?? 'text').toString();
    HapticFeedback.selectionClick();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SheetGlass(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!deleted)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                for (final e in const ['👍', '❤️', '😂', '😮', '😢', '🙏'])
                  Pressable(
                    onTap: () {
                      Navigator.pop(ctx);
                      _react(m, e);
                    },
                    minSize: 46,
                    child: Text(e, style: TextStyle(fontSize: 28, color: p.text)),
                  ),
              ]),
            ),
          if (!deleted) ...[
            SheetItem(icon: Icons.reply_rounded, label: 'রিপ্লাই', onTap: () {
              Navigator.pop(ctx);
              setState(() => replyTo = m);
              focus.requestFocus();
            }),
            if (type == 'text')
              SheetItem(icon: Icons.copy_rounded, label: 'কপি', onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: (m['body'] ?? '').toString()));
                toast(context, 'কপি করা হয়েছে।');
              }),
            if (type != 'call')
              SheetItem(icon: Icons.forward_rounded, label: 'ফরওয়ার্ড', onTap: () {
                Navigator.pop(ctx);
                _forward(m);
              }),
            if (mine && type == 'text')
              SheetItem(icon: Icons.edit_rounded, label: 'এডিট', onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  editing = m;
                  replyTo = null;
                });
                input.text = (m['body'] ?? '').toString();
                input.selection = TextSelection.collapsed(offset: input.text.length);
                focus.requestFocus();
              }),
          ],
          SheetItem(icon: Icons.visibility_off_rounded, label: 'শুধু আমার জন্য মুছো', color: p.muted, onTap: () {
            Navigator.pop(ctx);
            _confirmDelete(m, onlyMe: true);
          }),
          if (mine && !deleted)
            SheetItem(icon: Icons.delete_forever_rounded, label: 'সবার জন্য মুছো', color: p.danger, onTap: () {
              Navigator.pop(ctx);
              _confirmDelete(m, onlyMe: false);
            }),
        ]),
      ),
    );
  }

  Future<bool> _confirm(String title, String sub, {String action = 'ঠিক আছে', bool danger = true}) async {
    final p = Pal.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Glass(
          radius: 26,
          blur: 34,
          tint: p.sheet,
          strength: 3,
          padding: const EdgeInsets.all(22),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700, color: p.text)),
            const SizedBox(height: 8),
            Text(sub, textAlign: TextAlign.center, style: TextStyle(color: p.muted, height: 1.4)),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: Pressable(onTap: () => Navigator.pop(ctx, false), minSize: 46, child: Text('বাতিল', style: TextStyle(color: p.muted, fontWeight: FontWeight.w600)))),
              Expanded(child: Pressable(onTap: () => Navigator.pop(ctx, true), minSize: 46, child: Text(action, style: TextStyle(color: danger ? p.danger : p.accent, fontWeight: FontWeight.w800)))),
            ]),
          ]),
        ),
      ),
    );
    return ok == true;
  }

  Future<void> _confirmDelete(Map<String, dynamic> m, {required bool onlyMe}) async {
    final ok = await _confirm(onlyMe ? 'শুধু তোমার জন্য মুছবে?' : 'সবার জন্য মুছে ফেলবে?', onlyMe ? 'অন্যরা মেসেজটা দেখতে থাকবে।' : 'মেসেজটা সবার চ্যাট থেকে মুছে যাবে।', action: 'মুছো');
    if (!ok) return;
    try {
      await Api.delete('/api/chat/message/${m['id']}?scope=${onlyMe ? 'me' : 'everyone'}');
      if (onlyMe) await LocalStore.hide(roomKey, asInt(m['id']));
      await refresh();
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  void _chatMenu() {
    final p = Pal.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SheetGlass(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SheetItem(icon: Icons.search_rounded, label: 'চ্যাটে খোঁজো', onTap: () {
            Navigator.pop(ctx);
            setState(() => searching = true);
          }),
          if (!widget.group)
            SheetItem(icon: Icons.person_rounded, label: 'প্রোফাইল দেখো', onTap: () {
              Navigator.pop(ctx);
              _openProfile(widget.peerId!);
            }),
          if (!widget.group)
            SheetItem(
              icon: Icons.delete_sweep_rounded,
              label: 'চ্যাট ক্লিয়ার করো',
              color: p.danger,
              onTap: () async {
                Navigator.pop(ctx);
                if (!await _confirm('চ্যাট ক্লিয়ার করবে?', 'শুধু তোমার ফোন থেকে এই চ্যাটের সব মেসেজ মুছে যাবে।', action: 'ক্লিয়ার')) return;
                try {
                  await Api.delete('/api/chat/dm/${widget.peerId}/clear');
                  await LocalStore.clearRoom(roomKey);
                  setState(() => messages = []);
                  await refresh();
                } catch (e) {
                  if (mounted) toast(context, e.toString());
                }
              },
            ),
          if (!widget.group)
            SheetItem(
              icon: blockedByMe ? Icons.lock_open_rounded : Icons.block_rounded,
              label: blockedByMe ? 'আনব্লক করো' : 'ব্লক করো',
              color: blockedByMe ? p.accent : p.danger,
              onTap: () {
                Navigator.pop(ctx);
                _toggleBlock();
              },
            ),
        ]),
      ),
    );
  }

  Future<void> _toggleBlock() async {
    if (widget.peerId == null) return;
    if (!blockedByMe && !await _confirm('${widget.title}-কে ব্লক করবে?', 'ব্লক করলে সে তোমাকে মেসেজ বা কল করতে পারবে না।', action: 'ব্লক')) return;
    try {
      if (blockedByMe) {
        await Api.delete('/api/block/${widget.peerId}');
      } else {
        await Api.post('/api/block/${widget.peerId}');
      }
      await refresh();
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  void _openProfile(int id) {
    if (id == Session.userId) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => ProfilePage(userId: id)));
  }

  Future<void> _startCall(String kind) async {
    if (widget.peerId == null) return;
    await openCall(context, peerId: widget.peerId!, peerName: widget.title, avatarUrl: widget.avatarUrl, kind: kind);
    refresh();
  }

  Future<void> _communityCall() async {
    await openGroupCall(context, start: activeCall == null);
    _loadCall();
    refresh();
  }

  // ------------------------------------------------------------ UI
  String get _subtitle {
    if (widget.group) {
      if (groupTyping.isNotEmpty) return '${groupTyping.join(', ')} টাইপ করছে...';
      return onlineCount > 0 ? '$onlineCount জন অনলাইন' : (isCustomGroup ? 'গ্রুপ চ্যাট' : 'কমিউনিটি চ্যাট');
    }
    if (peerTyping) return 'টাইপ করছে...';
    if (peer.isEmpty) return '';
    return lastSeenText(asInt(peer['last_seen']), peer['online'] == true);
  }

  bool get _subtitleHighlight => peerTyping || groupTyping.isNotEmpty || (!widget.group && peer['online'] == true);

  List<Map<String, dynamic>> get _visible {
    if (!searching || searchCtl.text.trim().isEmpty) return messages;
    final q = searchCtl.text.trim().toLowerCase();
    return messages.where((m) {
      final t = (m['media_type'] ?? 'text').toString();
      if (t == 'text') return (m['body'] ?? '').toString().toLowerCase().contains(q);
      if (t == 'file') return jsonMap(m['body'])['name'].toString().toLowerCase().contains(q);
      return false;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return PopScope(
      canPop: panel == _Panel.none && !searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          if (panel != _Panel.none) {
            panel = _Panel.none;
          } else if (searching) {
            searching = false;
            searchCtl.clear();
          }
        });
      },
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: Column(children: [
            searching ? _searchBar(p) : _header(p),
            if (widget.group && !isCustomGroup && activeCall != null) _callBanner(p),
            Expanded(child: Stack(children: [
              _messageList(p),
              if (showDown)
                Positioned(
                  right: 14,
                  bottom: 10,
                  child: IconBtn(icon: Icons.keyboard_arrow_down_rounded, size: 44, onTap: () => scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut)),
                ),
            ])),
            if (replyTo != null) _replyBar(p),
            if (editing != null) _editBar(p),
            _inputArea(p),
            if (panel != _Panel.none) _panelView(p),
          ]),
        ),
      ),
    );
  }

  Widget _searchBar(Pal p) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Glass(
          radius: 26,
          blur: 26,
          padding: const EdgeInsets.fromLTRB(4, 2, 6, 2),
          child: Row(children: [
            IconBtn(icon: Icons.arrow_back_ios_new_rounded, size: 40, plain: true, onTap: () => setState(() {
                  searching = false;
                  searchCtl.clear();
                })),
            Expanded(
              child: TextField(
                controller: searchCtl,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                style: TextStyle(color: p.text, fontSize: 16),
                cursorColor: p.accent,
                decoration: InputDecoration(hintText: 'এই চ্যাটে খোঁজো...', hintStyle: TextStyle(color: p.faint), border: InputBorder.none),
              ),
            ),
          ]),
        ),
      );

  Widget _header(Pal p) {
    final peerName = widget.group ? widget.title : (peer.isEmpty ? widget.title : nameOf({'display_name': peer['display_name'], 'identifier': peer['identifier']}));
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Glass(
        radius: 26,
        blur: 26,
        padding: const EdgeInsets.fromLTRB(2, 5, 4, 5),
        child: Row(children: [
          IconBtn(icon: Icons.arrow_back_ios_new_rounded, size: 40, plain: true, onTap: () => Navigator.maybePop(context)),
          Expanded(
            child: Pressable(
              onTap: widget.group ? null : () => _openProfile(widget.peerId!),
              scale: .99,
              child: Row(children: [
                Avatar(url: widget.group ? '' : (peer['avatar_url'] ?? widget.avatarUrl).toString(), name: peerName, radius: 20, group: widget.group, online: !widget.group && peer['online'] == true),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(peerName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16.5, color: p.text)),
                    Text(_subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: _subtitleHighlight ? p.accent : p.muted)),
                  ]),
                ),
              ]),
            ),
          ),
          if (!widget.group && !blockedByMe && !blockedMe) ...[
            IconBtn(icon: Icons.videocam_rounded, plain: true, color: p.accent, onTap: () => _startCall('video')),
            IconBtn(icon: Icons.call_rounded, plain: true, color: p.accent, onTap: () => _startCall('audio')),
          ],
          if (widget.group && !isCustomGroup && activeCall == null && canStartCall) IconBtn(icon: Icons.call_rounded, plain: true, color: p.accent, onTap: _communityCall),
          IconBtn(icon: Icons.more_vert_rounded, plain: true, onTap: _chatMenu),
        ]),
      ),
    );
  }

  Widget _callBanner(Pal p) {
    final n = ((activeCall!['participants'] as List?) ?? []).length;
    final joined = activeCall!['joined'] == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
      child: Glass(
        radius: 20,
        tint: p.success,
        strength: 1.6,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(children: [
          Icon(Icons.graphic_eq_rounded, color: p.success),
          const SizedBox(width: 10),
          Expanded(child: Text('কমিউনিটি কল চলছে • $n জন', style: TextStyle(color: p.text, fontWeight: FontWeight.w600))),
          PrimaryButton(label: joined ? 'ফিরে যাও' : 'জয়েন', compact: true, onPressed: _communityCall),
        ]),
      ),
    );
  }

  Widget _messageList(Pal p) {
    if (loading) return const Center(child: CircularProgressIndicator());
    final list = _visible;
    if (list.isEmpty) {
      return Center(
        child: Glass(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 20),
          child: Text(searching ? 'কিছু পাওয়া যায়নি' : 'কথা শুরু করো', style: TextStyle(color: p.muted, fontSize: 15)),
        ),
      );
    }
    final n = list.length;
    return ListView.builder(
      controller: scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      itemCount: n,
      itemBuilder: (context, i) {
        final idx = n - 1 - i;
        final m = list[idx];
        final prev = idx > 0 ? list[idx - 1] : null;
        final next = idx < n - 1 ? list[idx + 1] : null;
        final d = DateTime.fromMillisecondsSinceEpoch(asInt(m['created_at']) * 1000);
        final showDay = prev == null || !sameDay(d, DateTime.fromMillisecondsSinceEpoch(asInt(prev['created_at']) * 1000));
        final isCall = m['media_type'] == 'call';
        final sameAbove = prev != null && !showDay && prev['media_type'] != 'call' && !isCall && asInt(prev['sender_id']) == asInt(m['sender_id']);
        final sameBelow = next != null && next['media_type'] != 'call' && !isCall && asInt(next['sender_id']) == asInt(m['sender_id']);
        return Column(children: [
          if (showDay) _dayChip(p, dayLabel(asInt(m['created_at']))),
          MessageRow(
            key: ValueKey(m['id']),
            m: m,
            mine: asInt(m['sender_id']) == Session.userId,
            group: widget.group,
            seen: asInt(m['id']) <= peerReadId,
            firstInRun: !sameAbove,
            lastInRun: !sameBelow,
            onLongPress: () => _messageMenu(m),
            onReply: () {
              if (m['deleted'] != true && !isCall) {
                HapticFeedback.selectionClick();
                setState(() => replyTo = m);
                focus.requestFocus();
              }
            },
            onOpenProfile: () => _openProfile(asInt(m['sender_id'])),
            onReact: (e) => _react(m, e),
            onCallBack: _startCall,
          ),
        ]);
      },
    );
  }

  Widget _dayChip(Pal p, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: Glass(
            radius: 14,
            blur: 12,
            shadow: false,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Text(text, style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w600)),
          ),
        ),
      );

  Widget _replyBar(Pal p) {
    final m = replyTo!;
    final who = asInt(m['sender_id']) == Session.userId ? 'তুমি' : nameOf(m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Glass(
        radius: 18,
        blur: 16,
        shadow: false,
        padding: const EdgeInsets.fromLTRB(12, 8, 2, 8),
        child: Row(children: [
          Container(width: 3, height: 34, decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(who, style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 13)),
              Text(previewOf(m), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 13)),
            ]),
          ),
          IconBtn(icon: Icons.close_rounded, plain: true, size: 40, onTap: () => setState(() => replyTo = null)),
        ]),
      ),
    );
  }

  Widget _editBar(Pal p) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
        child: Glass(
          radius: 18,
          blur: 16,
          shadow: false,
          padding: const EdgeInsets.fromLTRB(12, 8, 2, 8),
          child: Row(children: [
            Icon(Icons.edit_rounded, size: 18, color: p.accent),
            const SizedBox(width: 10),
            Expanded(child: Text('মেসেজ এডিট করছ', style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 13.5))),
            IconBtn(icon: Icons.close_rounded, plain: true, size: 40, onTap: () {
              setState(() => editing = null);
              input.clear();
            }),
          ]),
        ),
      );

  Widget _inputArea(Pal p) {
    if (!widget.group && (blockedByMe || blockedMe)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Glass(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(children: [
            Icon(Icons.block_rounded, color: p.danger, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(blockedByMe ? 'তুমি এই ব্যবহারকারীকে ব্লক করেছ' : 'এই ব্যবহারকারীকে মেসেজ পাঠানো যাচ্ছে না', style: TextStyle(color: p.muted))),
            if (blockedByMe) Pressable(onTap: _toggleBlock, minSize: 44, child: Text('আনব্লক', style: TextStyle(color: p.accent, fontWeight: FontWeight.w800))),
          ]),
        ),
      );
    }
    if (recording) return _recordingBar(p);
    final hasText = input.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: Glass(
            radius: 26,
            blur: 24,
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconBtn(
                icon: panel == _Panel.none ? Icons.emoji_emotions_outlined : Icons.keyboard_rounded,
                plain: true,
                color: p.muted,
                onTap: () {
                  FocusScope.of(context).unfocus();
                  setState(() => panel = panel == _Panel.none ? _Panel.emoji : _Panel.none);
                },
              ),
              Expanded(
                child: TextField(
                  controller: input,
                  focusNode: focus,
                  minLines: 1,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(color: p.text, fontSize: 16),
                  cursorColor: p.accent,
                  decoration: InputDecoration(hintText: 'মেসেজ লেখো...', hintStyle: TextStyle(color: p.faint), border: InputBorder.none, contentPadding: const EdgeInsets.symmetric(vertical: 13)),
                ),
              ),
              if (uploadingMedia)
                const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              else ...[
                IconBtn(icon: Icons.attach_file_rounded, plain: true, color: p.muted, onTap: _attachSheet),
                if (!hasText && editing == null) IconBtn(icon: Icons.photo_camera_rounded, plain: true, color: p.muted, onTap: () => pickImage(ImageSource.camera)),
              ],
            ]),
          ),
        ),
        const SizedBox(width: 8),
        Pressable(
          onTap: (hasText || editing != null) ? sendText : startRecording,
          minSize: 52,
          child: Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [p.accent, p.accent2]),
              border: Border.all(color: alpha(Colors.white, .35)),
              boxShadow: [BoxShadow(color: alpha(p.accent, .4), blurRadius: 16)],
            ),
            child: Icon((hasText || editing != null) ? (editing != null ? Icons.check_rounded : Icons.send_rounded) : Icons.mic_rounded, color: Colors.white, size: 24),
          ),
        ),
      ]),
    );
  }

  Widget _recordingBar(Pal p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Glass(
        radius: 28,
        blur: 24,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(children: [
          IconBtn(icon: Icons.delete_rounded, plain: true, color: p.danger, onTap: () => finishRecording(send: false)),
          _PulseDot(color: p.danger),
          const SizedBox(width: 8),
          Text(durText(recSeconds), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: p.text)),
          const SizedBox(width: 10),
          Expanded(child: SizedBox(height: 34, child: CustomPaint(painter: WavePainter(List<double>.from(levels), 0, p.accent, p.accent)))),
          const SizedBox(width: 8),
          Pressable(
            onTap: () => finishRecording(send: true),
            minSize: 48,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [p.accent, p.accent2])),
              child: const Icon(Icons.send_rounded, color: Colors.white, size: 21),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _panelView(Pal p) {
    return SizedBox(
      height: 290,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
        child: Glass(
          radius: 26,
          blur: 28,
          strength: 1.5,
          child: Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(10, 10, 10, 4), child: Row(children: [_panelTab(p, 'ইমোজি', _Panel.emoji), const SizedBox(width: 8), _panelTab(p, 'স্টিকার', _Panel.sticker)])),
            Expanded(child: panel == _Panel.emoji ? _emojiGrid(p) : _stickerGrid(p)),
          ]),
        ),
      ),
    );
  }

  Widget _panelTab(Pal p, String label, _Panel which) {
    final sel = panel == which;
    return Pressable(
      onTap: () => setState(() => panel = which),
      minSize: 40,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: sel ? alpha(p.accent, .22) : Colors.transparent),
        child: Text(label, style: TextStyle(fontWeight: sel ? FontWeight.w700 : FontWeight.w500, fontSize: 13.5, color: sel ? p.accent : p.muted)),
      ),
    );
  }

  Widget _emojiGrid(Pal p) {
    final cats = emojiCategories.keys.toList();
    final list = emojiCategories[cats[emojiCat]]!;
    return Column(children: [
      SizedBox(
        height: 42,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
          for (int i = 0; i < cats.length; i++)
            Pressable(
              onTap: () => setState(() => emojiCat = i),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), color: emojiCat == i ? alpha(p.text, .12) : Colors.transparent),
                alignment: Alignment.center,
                child: Text(cats[i], style: const TextStyle(fontSize: 22)),
              ),
            ),
        ]),
      ),
      Expanded(
        child: GridView.builder(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 8),
          itemCount: list.length,
          itemBuilder: (_, i) => Pressable(
            onTap: () {
              final sel = input.selection;
              final text = input.text;
              final start = sel.start < 0 ? text.length : sel.start;
              final end = sel.end < 0 ? text.length : sel.end;
              input.value = TextEditingValue(text: text.replaceRange(start, end, list[i]), selection: TextSelection.collapsed(offset: start + list[i].length));
            },
            child: Center(child: Text(list[i], style: const TextStyle(fontSize: 26))),
          ),
        ),
      ),
    ]);
  }

  Widget _stickerGrid(Pal p) {
    final pack = stickerPacks[stickerPack];
    return Column(children: [
      SizedBox(
        height: 40,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
          for (int i = 0; i < stickerPacks.length; i++)
            Pressable(
              onTap: () => setState(() => stickerPack = i),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), color: stickerPack == i ? alpha(p.text, .12) : Colors.transparent),
                alignment: Alignment.center,
                child: Text(stickerPacks[i].name, style: TextStyle(fontSize: 13, color: p.text, fontWeight: stickerPack == i ? FontWeight.w700 : FontWeight.w500)),
              ),
            ),
        ]),
      ),
      Expanded(
        child: GridView.builder(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 4, mainAxisSpacing: 10, crossAxisSpacing: 10),
          itemCount: pack.items.length,
          itemBuilder: (_, i) => Pressable(
            onTap: () => sendSticker(pack.items[i]),
            child: Container(
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), color: alpha(p.text, .06), border: Border.all(color: p.hairline)),
              child: Center(child: Text(pack.items[i], style: const TextStyle(fontSize: 38))),
            ),
          ),
        ),
      ),
    ]);
  }
}

class _PulseDot extends StatefulWidget {
  final Color color;
  const _PulseDot({required this.color});
  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: Tween<double>(begin: .25, end: 1).animate(c), child: Container(width: 11, height: 11, decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle)));
}
