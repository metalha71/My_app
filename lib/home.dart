import 'dart:async';
import 'package:flutter/material.dart';
import 'api.dart';
import 'call_page.dart';
import 'chat_page.dart';
import 'glass.dart';
import 'profile.dart';
import 'push.dart';
import 'notifications_page.dart';
import 'sound_service.dart';
import 'util.dart';

final ValueNotifier<int> totalUnread = ValueNotifier<int>(0);
final ValueNotifier<int> unreadNotifications = ValueNotifier<int>(0);

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  int tab = 0;
  Timer? _callPoll;
  Timer? _notificationPoll;
  String _lastShownCall = '';
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    setupPushNotifications();
    SoundService.loadSettings();
    _loadNotificationCount();
    _notificationPoll = Timer.periodic(const Duration(seconds: 20), (_) => _loadNotificationCount());
    _callPoll = Timer.periodic(const Duration(seconds: 3), (_) => _checkIncoming());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) _checkIncoming();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _callPoll?.cancel();
    _notificationPoll?.cancel();
    super.dispose();
  }

  Future<void> _loadNotificationCount() async {
    try {
      final r = await Api.get('/api/notifications');
      unreadNotifications.value = asInt(r['unread_count']);
    } catch (_) {}
  }

  Future<void> _openNotifications() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsPage()));
    _loadNotificationCount();
  }

  Future<void> _checkIncoming() async {
    if (!_foreground || ActiveCall.busy || !mounted) return;
    try {
      final r = await Api.get('/api/calls/incoming');
      final calls = (r['calls'] as List?) ?? [];
      if (calls.isEmpty || !mounted || ActiveCall.busy) return;
      final c = Map<String, dynamic>.from(calls.first as Map);
      final id = c['call_id'].toString();
      if (id == _lastShownCall) return;
      _lastShownCall = id;
      ActiveCall.busy = true;
      await Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => IncomingCallPage(
          callId: id,
          peerId: asInt(c['caller_id']),
          peerName: nameOf(c),
          avatarUrl: (c['avatar_url'] ?? '').toString(),
        ),
      ));
      ActiveCall.busy = false;
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[const ChatsTab(), const CallsTab(), const ProfileTab()];
    return Scaffold(
      extendBody: true,
      body: SafeArea(bottom: false, child: IndexedStack(index: tab, children: pages)),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(18, 0, 18, 12),
        child: _NavBar(index: tab, onChanged: (i) => setState(() => tab = i)),
      ),
    );
  }
}

class _NavBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onChanged;
  const _NavBar({required this.index, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    const items = [
      [Icons.chat_bubble_rounded, 'চ্যাট'],
      [Icons.call_rounded, 'কল'],
      [Icons.person_rounded, 'প্রোফাইল'],
    ];
    return Glass(
      radius: 32,
      blur: 30,
      padding: const EdgeInsets.all(6),
      child: SizedBox(
        height: 58,
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth / items.length;
          return Stack(children: [
            // the sliding "liquid" selection pill
            AnimatedPositioned(
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              left: w * index,
              top: 0,
              bottom: 0,
              width: w,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [alpha(AppColors.mint, .38), alpha(AppColors.blue, .28)]),
                  border: Border.all(color: alpha(Colors.white, .35)),
                  boxShadow: [BoxShadow(color: alpha(AppColors.mint, .25), blurRadius: 18)],
                ),
              ),
            ),
            Row(children: [
              for (int i = 0; i < items.length; i++)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () { SoundService.playClick(); onChanged(i); },
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Stack(clipBehavior: Clip.none, children: [
                        Icon(items[i][0] as IconData,
                            size: 23, color: index == i ? Colors.white : alpha(Colors.white, .6)),
                        if (i == 0)
                          Positioned(
                            right: -10,
                            top: -8,
                            child: ValueListenableBuilder<int>(
                              valueListenable: totalUnread,
                              builder: (_, n, __) => UnreadBadge(n),
                            ),
                          ),
                      ]),
                      const SizedBox(height: 3),
                      Text(items[i][1] as String,
                          style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: index == i ? FontWeight.w800 : FontWeight.w500,
                              color: index == i ? Colors.white : alpha(Colors.white, .6))),
                    ]),
                  ),
                ),
            ]),
          ]);
        }),
      ),
    );
  }
}

// ---------------------------------------------------------------- Chats tab
class ChatsTab extends StatefulWidget {
  const ChatsTab({super.key});
  @override
  State<ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends State<ChatsTab> {
  Map<String, dynamic>? group;
  List<Map<String, dynamic>> chats = [];
  Map<String, dynamic> retention = {};
  bool loading = true;
  String? error;
  Timer? _t;
  final search = TextEditingController();
  String query = '';

  @override
  void initState() {
    super.initState();
    load();
    _t = Timer.periodic(const Duration(seconds: 5), (_) => load());
  }

  @override
  void dispose() {
    _t?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> _openNotifications() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsPage()));
    try {
      final r = await Api.get('/api/notifications');
      unreadNotifications.value = asInt(r['unread_count']);
    } catch (_) {}
  }

  Future<void> load() async {
    try {
      final r = await Api.get('/api/chats');
      final list = ((r['chats'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final g = r['group'] == null ? null : Map<String, dynamic>.from(r['group'] as Map);
      var unread = asInt(g?['unread']);
      for (final c in list) {
        unread += asInt(c['unread']);
      }
      totalUnread.value = unread;
      if (!mounted) return;
      setState(() {
        chats = list;
        group = g;
        retention = r['retention'] is Map ? Map<String, dynamic>.from(r['retention'] as Map) : {};
        loading = false;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() {
        loading = false;
        error = e.toString();
      });
    }
  }

  void _openGroup() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const ChatPage(group: true, title: 'FAIRY TAIL গিল্ড')))
        .then((_) => load());
  }

  void _openUser(Map<String, dynamic> u) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatPage(group: false, peerId: asInt(u['id']), title: nameOf(u), avatarUrl: (u['avatar_url'] ?? '').toString()),
      ),
    ).then((_) => load());
  }

  String _lastLine(Map<String, dynamic>? m, {bool showSender = false, String senderName = ''}) {
    if (m == null) return '';
    final mine = asInt(m['sender_id']) == Session.userId;
    final text = previewOf(m);
    if (mine) return 'তুমি: $text';
    if (showSender && senderName.isNotEmpty) return '$senderName: $text';
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final q = query.trim().toLowerCase();
    final filtered = q.isEmpty ? chats : chats.where((c) => nameOf(c).toLowerCase().contains(q) || (c['identifier'] ?? '').toString().toLowerCase().contains(q)).toList();
    final gl = group?['last_message'] is Map ? Map<String, dynamic>.from(group!['last_message'] as Map) : null;
    final showGroup = q.isEmpty || 'fairy tail গিল্ড'.contains(q);

    return RefreshIndicator(
      onRefresh: load,
      color: AppColors.mint,
      backgroundColor: const Color(0xFF14204A),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 120),
        children: [
          Row(children: [
            const AppMark(size: 42),
            const SizedBox(width: 12),
            const Expanded(
              child: Text('FAIRY TAIL', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 2.5)),
            ),
            ValueListenableBuilder<int>(
              valueListenable: unreadNotifications,
              builder: (_, count, __) => Stack(clipBehavior: Clip.none, children: [
                GlassIconButton(icon: Icons.notifications_rounded, onTap: _openNotifications, size: 40, tooltip: 'নোটিফিকেশন'),
                if (count > 0) Positioned(right: -3, top: -4, child: UnreadBadge(count)),
              ]),
            ),
            const SizedBox(width: 8),
            GlassIconButton(icon: Icons.refresh_rounded, onTap: load, size: 40),
          ]),
          const SizedBox(height: 16),
          Glass(
            radius: 22,
            blur: 16,
            strength: .8,
            child: TextField(
              controller: search,
              onChanged: (v) => setState(() => query = v),
              style: const TextStyle(color: Colors.white),
              cursorColor: AppColors.mint,
              decoration: InputDecoration(
                hintText: 'খুঁজুন...',
                hintStyle: TextStyle(color: alpha(Colors.white, .5)),
                prefixIcon: const Icon(Icons.search_rounded, color: AppColors.muted),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (error != null && chats.isEmpty)
            Glass(padding: const EdgeInsets.all(18), child: Text(error!, style: const TextStyle(color: AppColors.muted))),
          if (showGroup)
            _tile(
              avatar: const Avatar(radius: 28, group: true, name: 'G'),
              title: 'FAIRY TAIL গিল্ড',
              subtitle: gl == null
                  ? 'গিল্ডের সবার সাথে কথা বলো'
                  : _lastLine(gl, showSender: true, senderName: nameOf(gl)),
              time: gl == null ? '' : listTime(asInt(gl['created_at'])),
              unread: asInt(group?['unread']),
              onTap: _openGroup,
              pinned: true,
            ),
          if (loading) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator(color: AppColors.mint))),
          for (final c in filtered)
            _tile(
              avatar: Avatar(url: (c['avatar_url'] ?? '').toString(), name: nameOf(c), radius: 28, online: c['online'] == true),
              title: nameOf(c),
              subtitle: c['last_message'] == null
                  ? 'চ্যাট শুরু করো 👋'
                  : _lastLine(Map<String, dynamic>.from(c['last_message'] as Map)),
              time: c['last_message'] == null ? '' : listTime(asInt((c['last_message'] as Map)['created_at'])),
              unread: asInt(c['unread']),
              onTap: () => _openUser(c),
            ),
          if (!loading && filtered.isEmpty && q.isNotEmpty)
            const Padding(padding: EdgeInsets.all(30), child: Center(child: Text('কাউকে পাওয়া যায়নি', style: TextStyle(color: AppColors.muted)))),
          const SizedBox(height: 18),
          if (retention.isNotEmpty)
            Center(
              child: Text(
                '🔒 গিল্ড মেসেজ ${retention['group_hours']} ঘণ্টা ও পার্সোনাল মেসেজ ${retention['dm_days']} দিন পর অটো ডিলিট হয়',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white38, fontSize: 10.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tile({
    required Widget avatar,
    required String title,
    required String subtitle,
    required String time,
    required int unread,
    required VoidCallback onTap,
    bool pinned = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Glass(
        radius: 26,
        blur: 18,
        strength: pinned ? 1.3 : .85,
        tint: pinned ? AppColors.mint : null,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        onTap: onTap,
        child: Row(children: [
          avatar,
          const SizedBox(width: 13),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(title,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
                ),
                if (time.isNotEmpty)
                  Text(time,
                      style: TextStyle(fontSize: 11, color: unread > 0 ? AppColors.mint : AppColors.muted, fontWeight: unread > 0 ? FontWeight.w700 : FontWeight.w400)),
              ]),
              const SizedBox(height: 4),
              Row(children: [
                Expanded(
                  child: Text(subtitle,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: alpha(Colors.white, .62))),
                ),
                if (unread > 0) ...[const SizedBox(width: 8), UnreadBadge(unread)],
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- Calls tab
class CallsTab extends StatefulWidget {
  const CallsTab({super.key});
  @override
  State<CallsTab> createState() => _CallsTabState();
}

class _CallsTabState extends State<CallsTab> {
  List<Map<String, dynamic>> calls = [];
  List<Map<String, dynamic>> users = [];
  bool loading = true;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    load();
    _t = Timer.periodic(const Duration(seconds: 8), (_) => load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final r = await Future.wait([Api.get('/api/calls/history'), Api.get('/api/users')]);
      if (!mounted) return;
      setState(() {
        calls = ((r[0]['calls'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        users = ((r[1]['users'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => loading = false);
    }
  }

  void callUser(int peerId, String name, String avatar) {
    if (ActiveCall.busy) return;
    ActiveCall.busy = true;
    Navigator.of(context)
        .push(MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => CallPage(peerId: peerId, peerName: name, avatarUrl: avatar, incoming: false),
        ))
        .then((_) {
      ActiveCall.busy = false;
      load();
    });
  }

  void _pickContact() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: .7,
        minChildSize: .4,
        maxChildSize: .92,
        expand: false,
        builder: (ctx, controller) => Glass(
          radius: 30,
          blur: 30,
          tint: const Color(0xFF1B2A5C),
          strength: 1.4,
          child: Column(children: [
            const SizedBox(height: 10),
            Container(width: 42, height: 4, decoration: BoxDecoration(color: Colors.white38, borderRadius: BorderRadius.circular(3))),
            const Padding(padding: EdgeInsets.all(16), child: Text('কাকে কল করবে?', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17))),
            Expanded(
              child: ListView(controller: controller, children: [
                for (final u in users)
                  ListTile(
                    leading: Avatar(url: (u['avatar_url'] ?? '').toString(), name: nameOf(u), radius: 22, online: u['online'] == true),
                    title: Text(nameOf(u), style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(u['online'] == true ? 'অনলাইন' : 'অফলাইন', style: TextStyle(color: u['online'] == true ? AppColors.mint : AppColors.muted, fontSize: 12)),
                    trailing: const Icon(Icons.call_rounded, color: AppColors.mint),
                    onTap: () {
                      Navigator.pop(ctx);
                      callUser(asInt(u['id']), nameOf(u), (u['avatar_url'] ?? '').toString());
                    },
                  ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  (IconData, Color, String) _style(Map<String, dynamic> c) {
    final out = c['direction'] == 'outgoing';
    switch (c['outcome']) {
      case 'connected':
        return (out ? Icons.call_made_rounded : Icons.call_received_rounded, AppColors.mint, durText(asInt(c['duration'])));
      case 'missed':
        return (Icons.call_missed_rounded, AppColors.danger, 'মিসড কল');
      case 'declined':
        return (Icons.call_received_rounded, AppColors.danger, 'রিজেক্ট করেছ');
      case 'rejected':
        return (Icons.call_made_rounded, AppColors.danger, 'রিজেক্ট করেছে');
      case 'ongoing':
        return (Icons.call_rounded, AppColors.mint, 'চলছে');
      default:
        return (Icons.call_made_rounded, AppColors.muted, 'উত্তর দেয়নি');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      RefreshIndicator(
        onRefresh: load,
        color: AppColors.mint,
        backgroundColor: const Color(0xFF14204A),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 130),
          children: [
            const Text('কল', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
            const SizedBox(height: 4),
            const Text('গিল্ডের বন্ধুদের ভয়েস কল করো', style: TextStyle(color: AppColors.muted)),
            const SizedBox(height: 18),
            if (loading) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator(color: AppColors.mint))),
            if (!loading && calls.isEmpty)
              Glass(
                radius: 26,
                padding: const EdgeInsets.all(26),
                child: const Column(children: [
                  Icon(Icons.call_rounded, size: 42, color: AppColors.mint),
                  SizedBox(height: 12),
                  Text('এখনো কোনো কল নেই।\nনিচের কল বাটনে চাপ দিয়ে কাউকে কল করো।', textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted, height: 1.5)),
                ]),
              ),
            for (final c in calls) _callTile(c),
          ],
        ),
      ),
      Positioned(
        right: 22,
        bottom: 108,
        child: GestureDetector(
          onTap: _pickContact,
          child: Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(colors: [AppColors.mint, AppColors.blue]),
              border: Border.all(color: alpha(Colors.white, .5)),
              boxShadow: [BoxShadow(color: alpha(AppColors.mint, .45), blurRadius: 24, offset: const Offset(0, 8))],
            ),
            child: const Icon(Icons.add_call, color: Color(0xFF05122B), size: 28),
          ),
        ),
      ),
    ]);
  }

  Widget _callTile(Map<String, dynamic> c) {
    final s = _style(c);
    final name = nameOf(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Glass(
        radius: 24,
        blur: 18,
        strength: .85,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(children: [
          Avatar(url: (c['avatar_url'] ?? '').toString(), name: name, radius: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: s.$2 == AppColors.danger ? AppColors.danger : Colors.white)),
              const SizedBox(height: 3),
              Row(children: [
                Icon(s.$1, size: 14, color: s.$2),
                const SizedBox(width: 5),
                Flexible(child: Text('${s.$3} • ${listTime(asInt(c['created_at']))}', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AppColors.muted))),
              ]),
            ]),
          ),
          IconButton(
            onPressed: () => callUser(asInt(c['peer_id']), name, (c['avatar_url'] ?? '').toString()),
            icon: const Icon(Icons.call_rounded, color: AppColors.mint),
          ),
        ]),
      ),
    );
  }
}
