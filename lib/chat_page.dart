import 'dart:async';
import 'dart:convert';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'api.dart';
import 'call_page.dart';
import 'emoji_data.dart';
import 'glass.dart';
import 'util.dart';

enum _Panel { none, emoji, sticker }

class ChatPage extends StatefulWidget {
  final bool group;
  final int? peerId;
  final String title;
  final String avatarUrl;
  const ChatPage({super.key, required this.group, this.peerId, required this.title, this.avatarUrl = ''});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final input = TextEditingController();
  final focus = FocusNode();
  final scroll = ScrollController();
  final AudioRecorder recorder = AudioRecorder();

  List<Map<String, dynamic>> messages = [];
  bool loading = true;
  bool sending = false;
  String _sig = '';
  Timer? _poll;

  int peerReadId = 0;
  bool peerTyping = false;
  List<String> groupTyping = [];
  Map<String, dynamic> peer = {};
  int onlineCount = 0;

  Map<String, dynamic>? replyTo;
  _Panel panel = _Panel.none;
  int emojiCat = 0;
  int stickerPack = 0;
  DateTime _lastTypingPing = DateTime.fromMillisecondsSinceEpoch(0);

  bool recording = false;
  bool uploadingMedia = false;
  int recSeconds = 0;
  Timer? _recTimer;
  String? _recPath;

  String get endpoint => widget.group ? '/api/chat/public' : '/api/chat/dm/${widget.peerId}';
  String get typingRoom => widget.group ? 'public' : 'dm:${widget.peerId}';

  @override
  void initState() {
    super.initState();
    refresh();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
    input.addListener(_onTextChanged);
    focus.addListener(() {
      if (focus.hasFocus && panel != _Panel.none) setState(() => panel = _Panel.none);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _recTimer?.cancel();
    input.dispose();
    focus.dispose();
    scroll.dispose();
    recorder.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    setState(() {});
    final now = DateTime.now();
    if (input.text.isNotEmpty && now.difference(_lastTypingPing).inSeconds >= 3) {
      _lastTypingPing = now;
      Api.post('/api/chat/typing', {'room': typingRoom}).catchError((_) => <String, dynamic>{});
    }
  }

  Future<void> refresh() async {
    try {
      final r = await Api.get(endpoint);
      final list = ((r['messages'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final sig = jsonEncode([list.map((m) => [m['id'], m['deleted']]).toList(), r['peer_read_id'], r['typing'], r['online_count']]);
      Map<String, dynamic> newPeer = peer;
      if (r['peer'] is Map) newPeer = Map<String, dynamic>.from(r['peer'] as Map);
      final typingList = widget.group ? ((r['typing'] as List?) ?? []).map((e) => e.toString()).toList() : <String>[];
      if (!mounted) return;
      final changed = sig != _sig || newPeer.toString() != peer.toString();
      _sig = sig;
      if (changed || loading) {
        setState(() {
          messages = list;
          peerReadId = asInt(r['peer_read_id']);
          peerTyping = !widget.group && r['typing'] == true;
          groupTyping = typingList;
          peer = newPeer;
          onlineCount = asInt(r['online_count']);
          loading = false;
        });
      }
    } catch (e) {
      if (mounted && loading) {
        setState(() => loading = false);
        toast(context, e.toString());
      }
    }
  }

  // ------------------------------------------------------------ sending
  Future<void> _sendPayload(Map<String, dynamic> payload) async {
    if (replyTo != null) payload['reply_to'] = asInt(replyTo!['id']);
    await Api.post(endpoint, payload);
    if (mounted) setState(() => replyTo = null);
    await refresh();
    if (scroll.hasClients) scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  Future<void> sendText() async {
    final text = input.text.trim();
    if (text.isEmpty || sending) return;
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

  void _attachSheet() {
    FocusScope.of(context).unfocus();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(14),
        child: Glass(
          radius: 30,
          blur: 30,
          tint: const Color(0xFF1B2A5C),
          strength: 1.4,
          padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 14),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _attachItem(Icons.photo_library_rounded, 'গ্যালারি', AppColors.violet, () {
              Navigator.pop(ctx);
              pickImage(ImageSource.gallery);
            }),
            _attachItem(Icons.photo_camera_rounded, 'ক্যামেরা', AppColors.pink, () {
              Navigator.pop(ctx);
              pickImage(ImageSource.camera);
            }),
          ]),
        ),
      ),
    );
  }

  Widget _attachItem(IconData icon, String label, Color color, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [color, alpha(color, .6)]),
              border: Border.all(color: alpha(Colors.white, .4)),
            ),
            child: Icon(icon, color: Colors.white, size: 28),
          ),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(fontSize: 12)),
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
      _recPath = path;
      recSeconds = 0;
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
      if (mounted) toast(context, 'রেকর্ডিং শুরু হয়নি: $e');
    }
  }

  Future<void> finishRecording({required bool send}) async {
    _recTimer?.cancel();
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
  void _messageMenu(Map<String, dynamic> m) {
    if (m['deleted'] == true) {
      _confirmDelete(m, onlyMe: true);
      return;
    }
    final mine = asInt(m['sender_id']) == Session.userId;
    final type = (m['media_type'] ?? 'text').toString();
    HapticFeedback.selectionClick();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(14),
        child: Glass(
          radius: 30,
          blur: 30,
          tint: const Color(0xFF1B2A5C),
          strength: 1.4,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.reply_rounded, color: AppColors.mint),
              title: const Text('রিপ্লাই'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() => replyTo = m);
                focus.requestFocus();
              },
            ),
            if (type == 'text')
              ListTile(
                leading: const Icon(Icons.copy_rounded, color: AppColors.blue),
                title: const Text('কপি'),
                onTap: () {
                  Navigator.pop(ctx);
                  Clipboard.setData(ClipboardData(text: (m['body'] ?? '').toString()));
                  toast(context, 'কপি করা হয়েছে।');
                },
              ),
            ListTile(
              leading: const Icon(Icons.visibility_off_rounded, color: AppColors.muted),
              title: const Text('শুধু আমার জন্য মুছো'),
              onTap: () {
                Navigator.pop(ctx);
                _confirmDelete(m, onlyMe: true);
              },
            ),
            if (mine)
              ListTile(
                leading: const Icon(Icons.delete_forever_rounded, color: AppColors.danger),
                title: const Text('সবার জন্য মুছো', style: TextStyle(color: AppColors.danger)),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmDelete(m, onlyMe: false);
                },
              ),
          ]),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(Map<String, dynamic> m, {required bool onlyMe}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Glass(
          radius: 28,
          blur: 30,
          tint: const Color(0xFF1B2A5C),
          strength: 1.5,
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(onlyMe ? 'শুধু তোমার জন্য মুছবে?' : 'সবার জন্য মুছে ফেলবে?', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(onlyMe ? 'অন্যরা মেসেজটা দেখতে থাকবে।' : 'মেসেজটা সবার চ্যাট থেকে মুছে যাবে।', style: const TextStyle(color: AppColors.muted)),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('বাতিল', style: TextStyle(color: AppColors.muted)))),
              Expanded(child: TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('মুছো', style: TextStyle(color: AppColors.danger, fontWeight: FontWeight.w800)))),
            ]),
          ]),
        ),
      ),
    );
    if (ok != true) return;
    try {
      await Api.delete('/api/chat/message/${m['id']}?scope=${onlyMe ? 'me' : 'everyone'}');
      await refresh();
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  void startCall() {
    if (widget.peerId == null || ActiveCall.busy) return;
    ActiveCall.busy = true;
    Navigator.of(context)
        .push(MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => CallPage(peerId: widget.peerId!, peerName: widget.title, avatarUrl: widget.avatarUrl, incoming: false),
        ))
        .then((_) => ActiveCall.busy = false);
  }

  // ------------------------------------------------------------ UI
  String get _subtitle {
    if (widget.group) {
      if (groupTyping.isNotEmpty) return '${groupTyping.join(', ')} টাইপ করছে...';
      return onlineCount > 0 ? '$onlineCount জন অনলাইন' : 'গিল্ডের সবার চ্যাট';
    }
    if (peerTyping) return 'টাইপ করছে...';
    if (peer.isEmpty) return '';
    return lastSeenText(asInt(peer['last_seen']), peer['online'] == true);
  }

  bool get _subtitleHighlight => peerTyping || groupTyping.isNotEmpty || (!widget.group && peer['online'] == true);

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: panel == _Panel.none,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && panel != _Panel.none) setState(() => panel = _Panel.none);
      },
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: Column(children: [
            _header(),
            Expanded(child: _messageList()),
            if (replyTo != null) _replyBar(),
            _inputBar(),
            if (panel != _Panel.none) _panelView(),
          ]),
        ),
      ),
    );
  }

  Widget _header() {
    final peerName = widget.group ? widget.title : (peer.isEmpty ? widget.title : nameOf({'display_name': peer['display_name'], 'identifier': peer['identifier']}));
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Glass(
        radius: 28,
        blur: 26,
        padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
        child: Row(children: [
          IconButton(onPressed: () => Navigator.maybePop(context), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20)),
          Avatar(
            url: widget.group ? '' : (peer['avatar_url'] ?? widget.avatarUrl).toString(),
            name: peerName,
            radius: 20,
            group: widget.group,
            online: !widget.group && peer['online'] == true,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(peerName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              Text(_subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: _subtitleHighlight ? AppColors.mint : AppColors.muted)),
            ]),
          ),
          if (!widget.group) IconButton(onPressed: startCall, tooltip: 'ভয়েস কল', icon: const Icon(Icons.call_rounded, color: AppColors.mint)),
          if (!widget.group)
            Tooltip(
              message: 'ভিডিও কল শীঘ্রই আসছে',
              child: IconButton(
                onPressed: () => toast(context, 'ভিডিও কল শীঘ্রই আসছে 🎥'),
                icon: Icon(Icons.videocam_rounded, color: alpha(Colors.white, .35)),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _messageList() {
    if (loading) return const Center(child: CircularProgressIndicator(color: AppColors.mint));
    if (messages.isEmpty) {
      return Center(
        child: Glass(
          radius: 26,
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 22),
          child: const Text('কথা শুরু করো 👋', style: TextStyle(color: AppColors.muted, fontSize: 15)),
        ),
      );
    }
    final n = messages.length;
    return ListView.builder(
      controller: scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      itemCount: n,
      itemBuilder: (context, i) {
        final idx = n - 1 - i;
        final m = messages[idx];
        final prev = idx > 0 ? messages[idx - 1] : null;
        final next = idx < n - 1 ? messages[idx + 1] : null;
        final d = DateTime.fromMillisecondsSinceEpoch(asInt(m['created_at']) * 1000);
        final showDay = prev == null || !sameDay(d, DateTime.fromMillisecondsSinceEpoch(asInt(prev['created_at']) * 1000));
        final sameSenderAbove = prev != null && !showDay && asInt(prev['sender_id']) == asInt(m['sender_id']);
        final sameSenderBelow = next != null && asInt(next['sender_id']) == asInt(m['sender_id']);
        return Column(children: [
          if (showDay) _dayChip(dayLabel(asInt(m['created_at']))),
          _MessageRow(
            key: ValueKey(m['id']),
            m: m,
            mine: asInt(m['sender_id']) == Session.userId,
            group: widget.group,
            seen: asInt(m['id']) <= peerReadId,
            firstInRun: !sameSenderAbove,
            lastInRun: !sameSenderBelow,
            onLongPress: () => _messageMenu(m),
            onReply: () {
              if (m['deleted'] != true) {
                HapticFeedback.selectionClick();
                setState(() => replyTo = m);
                focus.requestFocus();
              }
            },
          ),
        ]);
      },
    );
  }

  Widget _dayChip(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: Glass(
            radius: 14,
            blur: 12,
            strength: .8,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Text(text, style: const TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w600)),
          ),
        ),
      );

  Widget _replyBar() {
    final m = replyTo!;
    final who = asInt(m['sender_id']) == Session.userId ? 'তুমি' : nameOf(m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Glass(
        radius: 18,
        blur: 16,
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(children: [
          Container(width: 3, height: 34, decoration: BoxDecoration(color: AppColors.mint, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(who, style: const TextStyle(color: AppColors.mint, fontWeight: FontWeight.w800, fontSize: 12.5)),
              Text(previewOf(m), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
            ]),
          ),
          IconButton(onPressed: () => setState(() => replyTo = null), icon: const Icon(Icons.close_rounded, size: 20)),
        ]),
      ),
    );
  }

  Widget _inputBar() {
    if (recording) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        child: Glass(
          radius: 30,
          blur: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(children: [
            IconButton(onPressed: () => finishRecording(send: false), icon: const Icon(Icons.delete_rounded, color: AppColors.danger)),
            const _PulseDot(),
            const SizedBox(width: 8),
            Text(durText(recSeconds), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const Spacer(),
            const Text('রেকর্ড হচ্ছে...', style: TextStyle(color: AppColors.muted, fontSize: 12)),
            const SizedBox(width: 10),
            GestureDetector(
              onTap: () => finishRecording(send: true),
              child: Container(
                width: 46,
                height: 46,
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [AppColors.mint, AppColors.blue])),
                child: const Icon(Icons.send_rounded, color: Color(0xFF05122B), size: 22),
              ),
            ),
          ]),
        ),
      );
    }
    final hasText = input.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: Glass(
            radius: 28,
            blur: 24,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconButton(
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  setState(() => panel = panel == _Panel.none ? _Panel.emoji : _Panel.none);
                },
                icon: Icon(panel == _Panel.none ? Icons.emoji_emotions_outlined : Icons.keyboard_rounded, color: AppColors.muted),
              ),
              Expanded(
                child: TextField(
                  controller: input,
                  focusNode: focus,
                  minLines: 1,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  style: const TextStyle(color: Colors.white, fontSize: 15.5),
                  cursorColor: AppColors.mint,
                  decoration: InputDecoration(
                    hintText: 'মেসেজ লেখো...',
                    hintStyle: TextStyle(color: alpha(Colors.white, .45)),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
              if (uploadingMedia)
                const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.mint)))
              else
                IconButton(onPressed: _attachSheet, icon: const Icon(Icons.attach_file_rounded, color: AppColors.muted)),
            ]),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: hasText ? sendText : startRecording,
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(colors: [AppColors.mint, AppColors.blue]),
              border: Border.all(color: alpha(Colors.white, .5)),
              boxShadow: [BoxShadow(color: alpha(AppColors.mint, .4), blurRadius: 18)],
            ),
            child: Icon(hasText ? Icons.send_rounded : Icons.mic_rounded, color: const Color(0xFF05122B), size: 25),
          ),
        ),
      ]),
    );
  }

  Widget _panelView() {
    return SizedBox(
      height: 290,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
        child: Glass(
          radius: 28,
          blur: 28,
          strength: 1.2,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
              child: Row(children: [
                _panelTab('ইমোজি', _Panel.emoji),
                const SizedBox(width: 8),
                _panelTab('স্টিকার', _Panel.sticker),
              ]),
            ),
            Expanded(child: panel == _Panel.emoji ? _emojiGrid() : _stickerGrid()),
          ]),
        ),
      ),
    );
  }

  Widget _panelTab(String label, _Panel p) {
    final sel = panel == p;
    return GestureDetector(
      onTap: () => setState(() => panel = p),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: sel ? alpha(AppColors.mint, .28) : Colors.transparent,
          border: Border.all(color: sel ? alpha(Colors.white, .35) : Colors.transparent),
        ),
        child: Text(label, style: TextStyle(fontWeight: sel ? FontWeight.w800 : FontWeight.w500, fontSize: 13, color: sel ? Colors.white : AppColors.muted)),
      ),
    );
  }

  Widget _emojiGrid() {
    final cats = emojiCategories.keys.toList();
    final list = emojiCategories[cats[emojiCat]]!;
    return Column(children: [
      SizedBox(
        height: 40,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
          for (int i = 0; i < cats.length; i++)
            GestureDetector(
              onTap: () => setState(() => emojiCat = i),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: emojiCat == i ? alpha(Colors.white, .16) : Colors.transparent,
                ),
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
          itemBuilder: (_, i) => GestureDetector(
            onTap: () {
              final sel = input.selection;
              final text = input.text;
              final start = sel.start < 0 ? text.length : sel.start;
              final end = sel.end < 0 ? text.length : sel.end;
              final nt = text.replaceRange(start, end, list[i]);
              input.value = TextEditingValue(text: nt, selection: TextSelection.collapsed(offset: start + list[i].length));
            },
            child: Center(child: Text(list[i], style: const TextStyle(fontSize: 26))),
          ),
        ),
      ),
    ]);
  }

  Widget _stickerGrid() {
    final pack = stickerPacks[stickerPack];
    return Column(children: [
      SizedBox(
        height: 38,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
          for (int i = 0; i < stickerPacks.length; i++)
            GestureDetector(
              onTap: () => setState(() => stickerPack = i),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: stickerPack == i ? alpha(Colors.white, .16) : Colors.transparent,
                ),
                alignment: Alignment.center,
                child: Text(stickerPacks[i].name, style: TextStyle(fontSize: 12.5, fontWeight: stickerPack == i ? FontWeight.w800 : FontWeight.w500)),
              ),
            ),
        ]),
      ),
      Expanded(
        child: GridView.builder(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 4, mainAxisSpacing: 10, crossAxisSpacing: 10),
          itemCount: pack.items.length,
          itemBuilder: (_, i) => GestureDetector(
            onTap: () => sendSticker(pack.items[i]),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: alpha(Colors.white, .07),
                border: Border.all(color: alpha(Colors.white, .14)),
              ),
              child: Center(child: Text(pack.items[i], style: const TextStyle(fontSize: 38))),
            ),
          ),
        ),
      ),
    ]);
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot();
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
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween<double>(begin: .25, end: 1).animate(c),
        child: Container(width: 12, height: 12, decoration: const BoxDecoration(color: AppColors.danger, shape: BoxShape.circle)),
      );
}

// ------------------------------------------------------------------ message bubble
class _MessageRow extends StatefulWidget {
  final Map<String, dynamic> m;
  final bool mine;
  final bool group;
  final bool seen;
  final bool firstInRun;
  final bool lastInRun;
  final VoidCallback onLongPress;
  final VoidCallback onReply;
  const _MessageRow({
    super.key,
    required this.m,
    required this.mine,
    required this.group,
    required this.seen,
    required this.firstInRun,
    required this.lastInRun,
    required this.onLongPress,
    required this.onReply,
  });

  @override
  State<_MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<_MessageRow> {
  double dx = 0;

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final mine = widget.mine;
    final type = (m['media_type'] ?? 'text').toString();
    final maxW = MediaQuery.of(context).size.width * .78;
    final time = clock(asInt(m['created_at']));

    final bigRadius = const Radius.circular(22);
    final smallRadius = const Radius.circular(6);
    final radius = BorderRadius.only(
      topLeft: (!mine && !widget.firstInRun) ? smallRadius : bigRadius,
      topRight: (mine && !widget.firstInRun) ? smallRadius : bigRadius,
      bottomLeft: (!mine && widget.lastInRun) ? smallRadius : bigRadius,
      bottomRight: (mine && widget.lastInRun) ? smallRadius : bigRadius,
    );

    Widget meta() => Row(mainAxisSize: MainAxisSize.min, children: [
          Text(time, style: TextStyle(fontSize: 10, color: alpha(Colors.white, .62))),
          if (mine && type != 'deleted') ...[
            const SizedBox(width: 3),
            Icon(
              (!widget.group && widget.seen) ? Icons.done_all_rounded : Icons.done_rounded,
              size: 14,
              color: (!widget.group && widget.seen) ? const Color(0xFF6EE7F9) : alpha(Colors.white, .62),
            ),
          ],
        ]);

    Widget content;
    if (type == 'sticker') {
      content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
          if (widget.group && !mine && widget.firstInRun) _senderName(m),
          Text((m['body'] ?? '').toString(), style: const TextStyle(fontSize: 76, height: 1.15)),
          meta(),
        ]),
      );
    } else {
      content = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: Container(
          padding: type == 'image' ? const EdgeInsets.all(4) : const EdgeInsets.fromLTRB(13, 9, 12, 7),
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: mine
                  ? [alpha(AppColors.mint, .55), alpha(AppColors.blue, .50)]
                  : [alpha(Colors.white, .20), alpha(Colors.white, .08)],
            ),
            border: Border.all(color: alpha(Colors.white, mine ? .36 : .20)),
            boxShadow: [BoxShadow(color: alpha(Colors.black, .14), blurRadius: 10, offset: const Offset(0, 4))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (widget.group && !mine && widget.firstInRun)
              Padding(padding: EdgeInsets.only(left: type == 'image' ? 8 : 0, top: type == 'image' ? 4 : 0), child: _senderName(m)),
            if (m['reply'] is Map) _replyPreview(Map<String, dynamic>.from(m['reply'] as Map)),
            _body(m, type, mine),
            const SizedBox(height: 3),
            Padding(
              padding: EdgeInsets.only(right: type == 'image' ? 6 : 0, bottom: type == 'image' ? 2 : 0),
              child: Align(alignment: Alignment.centerRight, child: meta()),
            ),
          ]),
        ),
      );
    }

    return GestureDetector(
      onLongPress: widget.onLongPress,
      onHorizontalDragUpdate: (d) {
        setState(() => dx = (dx + d.delta.dx).clamp(0.0, 70.0));
      },
      onHorizontalDragEnd: (_) {
        if (dx > 50) widget.onReply();
        setState(() => dx = 0);
      },
      onHorizontalDragCancel: () => setState(() => dx = 0),
      child: Padding(
        padding: EdgeInsets.only(top: widget.firstInRun ? 6 : 2, bottom: 1),
        child: Transform.translate(
          offset: Offset(dx, 0),
          child: Row(
            mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [content],
          ),
        ),
      ),
    );
  }

  Widget _senderName(Map<String, dynamic> m) => Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: Text(nameOf(m), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: nameColor(asInt(m['sender_id'])))),
      );

  Widget _replyPreview(Map<String, dynamic> r) {
    final text = previewOf({'media_type': r['media_type'], 'body': r['body']});
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
      decoration: BoxDecoration(
        color: alpha(Colors.black, .22),
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: widget.mine ? Colors.white : AppColors.mint, width: 3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text((r['sender'] ?? '').toString(), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: widget.mine ? Colors.white : AppColors.mint)),
        Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
      ]),
    );
  }

  Widget _body(Map<String, dynamic> m, String type, bool mine) {
    switch (type) {
      case 'deleted':
        return Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.block_rounded, size: 15, color: alpha(Colors.white, .55)),
          const SizedBox(width: 6),
          Text('এই মেসেজ মুছে ফেলা হয়েছে', style: TextStyle(fontStyle: FontStyle.italic, color: alpha(Colors.white, .6), fontSize: 13.5)),
        ]);
      case 'image':
        final url = Api.mediaUrl((m['media_url'] ?? '').toString());
        return GestureDetector(
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ImageViewer(url: url))),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Image.network(
              url,
              width: 240,
              fit: BoxFit.cover,
              loadingBuilder: (c, child, p) => p == null
                  ? child
                  : Container(width: 240, height: 180, color: alpha(Colors.white, .08), child: const Center(child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.mint))),
              errorBuilder: (_, __, ___) => Container(
                  width: 240, height: 120, color: alpha(Colors.white, .08), child: const Center(child: Icon(Icons.broken_image_rounded, color: Colors.white38))),
            ),
          ),
        );
      case 'voice':
        return VoiceBubble(url: Api.mediaUrl((m['media_url'] ?? '').toString()), seconds: asInt(m['body']));
      default:
        return Text((m['body'] ?? '').toString(), style: const TextStyle(color: Colors.white, fontSize: 15.5, height: 1.35));
    }
  }
}

// ------------------------------------------------------------------ voice bubble
final ValueNotifier<String?> _nowPlaying = ValueNotifier<String?>(null);

class VoiceBubble extends StatefulWidget {
  final String url;
  final int seconds;
  const VoiceBubble({super.key, required this.url, required this.seconds});
  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  AudioPlayer? player;
  bool playing = false;
  Duration pos = Duration.zero;
  Duration? dur;
  final List<StreamSubscription> subs = [];

  @override
  void initState() {
    super.initState();
    _nowPlaying.addListener(_onOtherPlay);
  }

  void _onOtherPlay() {
    if (_nowPlaying.value != widget.url && playing) {
      player?.pause();
      if (mounted) setState(() => playing = false);
    }
  }

  AudioPlayer _ensure() {
    var p = player;
    if (p != null) return p;
    p = AudioPlayer();
    player = p;
    subs.add(p.onPlayerStateChanged.listen((s) {
      if (!mounted) return;
      setState(() {
        playing = s == PlayerState.playing;
        if (s == PlayerState.completed) pos = Duration.zero;
      });
    }));
    subs.add(p.onDurationChanged.listen((d) {
      if (mounted) setState(() => dur = d);
    }));
    subs.add(p.onPositionChanged.listen((d) {
      if (mounted) setState(() => pos = d);
    }));
    return p;
  }

  Future<void> toggle() async {
    try {
      final p = _ensure();
      if (playing) {
        await p.pause();
      } else {
        _nowPlaying.value = widget.url;
        if (p.state == PlayerState.paused) {
          await p.resume();
        } else {
          await p.play(UrlSource(widget.url));
        }
      }
    } catch (e) {
      if (mounted) toast(context, 'ভয়েস মেসেজ চালানো যায়নি।');
    }
  }

  @override
  void dispose() {
    _nowPlaying.removeListener(_onOtherPlay);
    for (final s in subs) {
      s.cancel();
    }
    player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = (dur?.inMilliseconds ?? widget.seconds * 1000).toDouble();
    final value = total <= 0 ? 0.0 : (pos.inMilliseconds / total).clamp(0.0, 1.0);
    final shown = playing || pos > Duration.zero ? pos.inSeconds : (dur?.inSeconds ?? widget.seconds);
    return SizedBox(
      width: 210,
      child: Row(children: [
        GestureDetector(
          onTap: toggle,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(shape: BoxShape.circle, color: alpha(Colors.white, .22), border: Border.all(color: alpha(Colors.white, .35))),
            child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 26),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: Colors.white,
                inactiveTrackColor: alpha(Colors.white, .28),
                thumbColor: Colors.white,
              ),
              child: Slider(
                value: value,
                onChanged: (v) async {
                  if (total <= 0) return;
                  await _ensure().seek(Duration(milliseconds: (v * total).round()));
                },
              ),
            ),
            Padding(padding: const EdgeInsets.only(left: 4), child: Text(durText(shown), style: TextStyle(fontSize: 10.5, color: alpha(Colors.white, .7)))),
          ]),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ full screen image
class ImageViewer extends StatelessWidget {
  final String url;
  const ImageViewer({super.key, required this.url});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: alpha(Colors.black, .92),
      body: Stack(children: [
        Positioned.fill(
          child: InteractiveViewer(
            minScale: 1,
            maxScale: 5,
            child: Center(child: Image.network(url, fit: BoxFit.contain)),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: GlassIconButton(icon: Icons.close_rounded, onTap: () => Navigator.pop(context)),
          ),
        ),
      ]),
    );
  }
}
